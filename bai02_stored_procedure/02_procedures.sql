-- =====================================================
-- 02_procedures.sql
-- 3 stored procedure:
--   sp_check_thoi_han : Check thời hạn giao dịch
--   sp_check_han_muc  : Check hạn mức giao dịch
--   sp_dat_lenh       : Check cả 2, Pass-Pass thì tạo lệnh, ngược lại hủy
-- Chạy file này SAU 01_schema.sql
-- =====================================================

USE hmgd_db;

-- Đổi dấu kết thúc câu lệnh từ ; sang $$
-- để MySQL không hiểu nhầm các dấu ; bên trong procedure là kết thúc.
DELIMITER $$

-- -----------------------------------------------------
-- SP1: CHECK THỜI HẠN GIAO DỊCH
--   Thời hạn HMGD >= Ngày đặt lệnh => PASS
--   Thời hạn HMGD <  Ngày đặt lệnh => FAIL
--   Không tìm thấy khách hàng / hạn mức  => FAIL
--   Ngày đặt lệnh lưu cả giờ (DATETIME), còn thời hạn chỉ là ngày (DATE).
--   Nếu so sánh trực tiếp, MySQL hiểu thời hạn là 00:00:00 của ngày đó,
--   nên lệnh đặt lúc 10h sáng ngày hết hạn sẽ bị FAIL sai.
--   Vì vậy dùng DATE() để chỉ lấy phần ngày của thời điểm đặt lệnh.
-- -----------------------------------------------------
DROP PROCEDURE IF EXISTS sp_check_thoi_han $$
CREATE PROCEDURE sp_check_thoi_han(
    IN  p_cif            VARCHAR(20),
    IN  p_ngay_dat_lenh  DATETIME,
    OUT p_ket_qua        VARCHAR(4)
)
BEGIN
    DECLARE v_thoi_han DATE DEFAULT NULL;

    -- Từ CIF -> khách hàng -> JOIN sang hạn mức -> lấy thời hạn
    SELECT h.thoi_han
      INTO v_thoi_han
      FROM khach_hang k
      JOIN danh_muc_hmgd h ON k.danh_muc_hmgd_id = h.id
     WHERE k.cif = p_cif;

    IF v_thoi_han IS NOT NULL AND v_thoi_han >= DATE(p_ngay_dat_lenh) THEN
        SET p_ket_qua = 'PASS';
    ELSE
        SET p_ket_qua = 'FAIL';
    END IF;
END $$

-- -----------------------------------------------------
-- SP2: CHECK HẠN MỨC GIAO DỊCH
--   TGD + Giá trị giao dịch <= Hạn mức => PASS
--   TGD + Giá trị giao dịch >  Hạn mức => FAIL
--   Không tìm thấy khách hàng / hạn mức  => FAIL
-- -----------------------------------------------------
DROP PROCEDURE IF EXISTS sp_check_han_muc $$
CREATE PROCEDURE sp_check_han_muc(
    IN  p_cif                VARCHAR(20),
    IN  p_gia_tri_giao_dich  DECIMAL(18,3),
    OUT p_ket_qua            VARCHAR(4)
)
BEGIN
    DECLARE v_tgd     DECIMAL(18,3) DEFAULT NULL;
    DECLARE v_han_muc DECIMAL(18,3) DEFAULT NULL;

    -- IFNULL: khách mới chưa giao dịch có thể có TGD = NULL,
    -- mà NULL + số = NULL nên phải đổi về 0
    SELECT IFNULL(k.tgd, 0), h.gia_tri
      INTO v_tgd, v_han_muc
      FROM khach_hang k
      JOIN danh_muc_hmgd h ON k.danh_muc_hmgd_id = h.id
     WHERE k.cif = p_cif;

    IF v_han_muc IS NOT NULL AND v_tgd + p_gia_tri_giao_dich <= v_han_muc THEN
        SET p_ket_qua = 'PASS';
    ELSE
        SET p_ket_qua = 'FAIL';
    END IF;
END $$

-- -----------------------------------------------------
-- SP3: CHECK THỜI HẠN + HẠN MỨC, TẠO HOẶC HỦY LỆNH
--   TH1: PASS, PASS            => YES, tạo lệnh + cộng dồn TGD
--   TH2: có ít nhất một FAIL   => NO, hủy lệnh
-- -----------------------------------------------------
DROP PROCEDURE IF EXISTS sp_dat_lenh $$
CREATE PROCEDURE sp_dat_lenh(
    IN p_cif                VARCHAR(20),
    IN p_ma_lenh            VARCHAR(20),
    IN p_gia_tri_giao_dich  DECIMAL(18,3),
    IN p_ngay_dat_lenh      DATETIME
)
BEGIN
    DECLARE v_kq_thoi_han VARCHAR(4);
    DECLARE v_kq_han_muc  VARCHAR(4);
    DECLARE v_lock        INT;

    -- Giống catch trong Java: có lỗi SQL bất kỳ thì
    -- hoàn tác toàn bộ (ROLLBACK) rồi ném lỗi ra ngoài (RESIGNAL)
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    -- Khóa dòng khách hàng tới khi COMMIT/ROLLBACK.
    -- Tránh trường hợp 2 lệnh đặt cùng lúc đều đọc TGD cũ, đều PASS,
    -- rồi cộng vào làm TGD vượt hạn mức.
    SELECT 1 INTO v_lock
      FROM khach_hang
     WHERE cif = p_cif
       FOR UPDATE;

    CALL sp_check_thoi_han(p_cif, p_ngay_dat_lenh,     v_kq_thoi_han);
    CALL sp_check_han_muc (p_cif, p_gia_tri_giao_dich, v_kq_han_muc);

    IF v_kq_thoi_han = 'PASS' AND v_kq_han_muc = 'PASS' THEN
        -- TH1: tạo lệnh
        INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh)
        VALUES (p_ma_lenh, p_cif, p_gia_tri_giao_dich, p_ngay_dat_lenh);

        -- TGD là tổng tích lũy nên phải cộng thêm giá trị lệnh vừa tạo
        UPDATE khach_hang
           SET tgd = IFNULL(tgd, 0) + p_gia_tri_giao_dich
         WHERE cif = p_cif;

        COMMIT;

        SELECT 'YES'                 AS ket_qua,
               'Tạo lệnh thành công' AS thong_bao,
               v_kq_thoi_han         AS check_thoi_han,
               v_kq_han_muc          AS check_han_muc;
    ELSE
        -- TH2: hủy lệnh, không ghi gì vào database
        ROLLBACK;

        SELECT 'NO'          AS ket_qua,
               'Hủy lệnh'    AS thong_bao,
               v_kq_thoi_han AS check_thoi_han,
               v_kq_han_muc  AS check_han_muc;
    END IF;
END $$

-- Trả dấu kết thúc câu lệnh về lại ;
DELIMITER ;
