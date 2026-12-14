-- =====================================================
-- 02_procedures.sql
-- 3 stored procedure:
--   sp_check_thoi_han : Check thời hạn giao dịch
--   sp_check_han_muc  : Check hạn mức giao dịch
--   sp_dat_lenh       : Check cả 2, Pass-Pass thì tạo lệnh, ngược lại hủy
-- Chạy file này SAU 01_schema.sql
--
-- Phân biệt 2 loại kết quả không thành công:
--   Lỗi nghiệp vụ (đầu vào sai, CIF không tồn tại, chưa có HMGD,
--     quá hạn, vượt hạn mức, xung đột mã lệnh...)
--     => KHÔNG phát sinh lỗi SQL. Trả qua tham số OUT:
--        ket_qua = 'FAIL' (SP1/SP2) hoặc 'NO' (SP3), kèm ma_loi và lý do.
--   Lỗi SQL (deadlock 1213, lock wait timeout 1205, vi phạm ràng buộc,
--     lỗi dữ liệu, SIGNAL nội bộ...)
--     => SP3 ROLLBACK transaction do chính nó mở rồi RESIGNAL ném lỗi
--        ra cho bên gọi. KHÔNG đổi thành 'NO' để không che giấu lỗi.
--
-- Lỗi chuyển đổi tham số (ví dụ '2026-02-30', 'abc' cho số, chuỗi quá
-- 255 ký tự) xảy ra KHI GÁN THAM SỐ, TRƯỚC khi thân procedure chạy.
-- Handler bên trong procedure KHÔNG bắt được các lỗi này; bên gọi nhận
-- trực tiếp lỗi SQL (1292, 1366, 1264, 1406...).
--
-- Mã lỗi nghiệp vụ (ma_loi):
--   OK, DA_GHI_NHAN,
--   CIF_TRONG, CIF_QUA_DAI, CIF_KHONG_HOP_LE, CIF_KHONG_TON_TAI,
--   MA_LENH_TRONG, MA_LENH_QUA_DAI, MA_LENH_KHONG_HOP_LE, XUNG_DOT_MA_LENH,
--   GIA_TRI_TRONG, GIA_TRI_KHONG_DUONG, GIA_TRI_CO_PHAN_LE, GIA_TRI_VUOT_MIEN,
--   NGAY_TRONG, NGAY_KHONG_HOP_LE,
--   CHUA_GAN_HMGD, HMGD_KHONG_TON_TAI, HMGD_THIEU_DU_LIEU,
--   QUA_THOI_HAN, VUOT_HAN_MUC
--
-- Quy tắc kiểm tra chuỗi (CIF, mã lệnh), giống hệt nhau ở cả 3 procedure:
--   NULL                                   => *_TRONG
--   rỗng hoặc chỉ có khoảng trắng          => *_TRONG
--       NOT REGEXP_LIKE(x, '[^[:space:]]')  (không có ký tự nào khác khoảng trắng)
--   dài hơn 50 ký tự                       => *_QUA_DAI
--   có ký tự ngoài A-Z a-z 0-9 _ -         => *_KHONG_HOP_LE
--       REGEXP_LIKE(x, '[^A-Za-z0-9_-]', 'c')
--   còn lại                                => hợp lệ, chuẩn hóa bằng UPPER()
--
-- Vì sao không dùng '^\\s*$' và '^[A-Za-z0-9_-]+$':
--   1. Dấu gạch ngược phải qua 2 tầng: chuỗi SQL ('\\' thành '\') rồi
--      regex ICU. Kết quả phụ thuộc sql_mode NO_BACKSLASH_ESCAPES và dễ
--      bị nhân đôi khi copy ('^\\\\s*$' lại có nghĩa hoàn toàn khác).
--   2. Trong ICU, '$' không ở chế độ multiline khớp cả TRƯỚC ký tự xuống
--      dòng ở cuối chuỗi, nên 'L001' + LF có thể lọt qua '^...+$'.
--   Dạng "tìm ký tự bị cấm" không cần neo và không cần gạch ngược.
--   (Các ví dụ có gạch ngược ở trên chỉ nằm trong comment ngoài thân
--   procedure, không được lưu vào định nghĩa procedure.)
-- =====================================================

SET NAMES utf8mb4;

-- Procedure ghi nhớ sql_mode lúc tạo. Strict mode bắt buộc để dữ liệu
-- sai kiểu bị từ chối thay vì bị chuyển thành giá trị rác.
SET SESSION sql_mode = 'ONLY_FULL_GROUP_BY,STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION';

USE hmgd_db;

-- Đổi dấu kết thúc câu lệnh từ ; sang $$
-- để MySQL không hiểu nhầm các dấu ; bên trong procedure là kết thúc.
DELIMITER $$

-- -----------------------------------------------------
-- SP1: CHECK THỜI HẠN GIAO DỊCH
--   Thời hạn HMGD >= DATE(Ngày đặt lệnh) => PASS
--   Thời hạn HMGD <  DATE(Ngày đặt lệnh) => FAIL
--   Ngày đặt lệnh lưu cả giờ (DATETIME(3)), còn thời hạn chỉ là ngày (DATE).
--   Nếu so sánh trực tiếp, MySQL hiểu thời hạn là 00:00:00 của ngày đó,
--   nên lệnh đặt lúc 10h sáng ngày hết hạn sẽ bị FAIL sai.
--   Vì vậy dùng DATE() để chỉ lấy phần ngày của thời điểm đặt lệnh.
--
--   p_cif là VARCHAR(255) (rộng hơn cột 50) để chuỗi 51..255 ký tự vẫn vào
--   được procedure và bị từ chối bằng lỗi nghiệp vụ CIF_QUA_DAI.
--   Đọc khách hàng + HMGD trong MỘT câu, bằng locking read (FOR SHARE):
--   luôn đọc bản mới nhất đã COMMIT; khi được gọi từ sp_dat_lenh thì đọc
--   đúng trạng thái đang bị khóa.
-- -----------------------------------------------------
DROP PROCEDURE IF EXISTS sp_check_thoi_han $$
CREATE PROCEDURE sp_check_thoi_han(
    IN  p_cif            VARCHAR(255),
    IN  p_ngay_dat_lenh  DATETIME(3),
    OUT p_ket_qua        VARCHAR(4),
    OUT p_ma_loi         VARCHAR(100),
    OUT p_ly_do          VARCHAR(255)
)
sp: BEGIN
    DECLARE v_cif            VARCHAR(50)     DEFAULT NULL;
    DECLARE v_hmgd_id        BIGINT UNSIGNED DEFAULT NULL;
    DECLARE v_hmgd_ton_tai   TINYINT         DEFAULT 0;
    DECLARE v_thoi_han       DATE            DEFAULT NULL;
    DECLARE v_not_found      TINYINT         DEFAULT 0;

    -- SELECT ... INTO không có dòng nào: chỉ bật cờ, xử lý như lỗi nghiệp vụ.
    -- Handler này chỉ bắt NOT FOUND (SQLSTATE '02000'), không che lỗi khác.
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_not_found = 1;

    -- Mặc định FAIL, chỉ đổi thành PASS khi qua hết các bước
    SET p_ket_qua = 'FAIL', p_ma_loi = NULL, p_ly_do = NULL;

    -- ---------- 1. Kiểm tra CIF ----------
    -- Trống: NULL, chuỗi rỗng, hoặc KHÔNG có ký tự nào khác khoảng trắng
    -- ([[:space:]] gồm dấu cách, tab, CR, LF, VT, FF, NBSP...).
    -- Sai định dạng: CÓ ít nhất một ký tự ngoài A-Z a-z 0-9 _ -.
    -- Cố ý không dùng dấu neo ^ $ và không dùng dấu gạch ngược, xem
    -- giải thích ở đầu file.
    IF p_cif IS NULL OR NOT REGEXP_LIKE(p_cif, '[^[:space:]]') THEN
        SET p_ma_loi = 'CIF_TRONG', p_ly_do = 'CIF không được để trống';
        LEAVE sp;
    END IF;

    IF CHAR_LENGTH(p_cif) > 50 THEN
        SET p_ma_loi = 'CIF_QUA_DAI', p_ly_do = 'CIF dài quá 50 ký tự';
        LEAVE sp;
    END IF;

    IF REGEXP_LIKE(p_cif, '[^A-Za-z0-9_-]', 'c') THEN
        SET p_ma_loi = 'CIF_KHONG_HOP_LE',
            p_ly_do  = 'CIF chỉ được chứa chữ, số, _ và -, không có khoảng trắng';
        LEAVE sp;
    END IF;

    SET v_cif = UPPER(p_cif);

    -- ---------- 2. Kiểm tra ngày đặt lệnh ----------
    IF p_ngay_dat_lenh IS NULL THEN
        SET p_ma_loi = 'NGAY_TRONG', p_ly_do = 'Ngày đặt lệnh không được để trống';
        LEAVE sp;
    END IF;

    -- Phòng thủ: nếu chạy ở chế độ không strict, ngày sai có thể bị đổi
    -- thành 0000-00-00 thay vì báo lỗi.
    IF p_ngay_dat_lenh < '1000-01-01 00:00:00.000' THEN
        SET p_ma_loi = 'NGAY_KHONG_HOP_LE', p_ly_do = 'Ngày đặt lệnh không hợp lệ';
        LEAVE sp;
    END IF;

    -- ---------- 3. Đọc khách hàng + HMGD (một câu, locking read) ----------
    -- LEFT JOIN: khách chưa gán HMGD vẫn trả về 1 dòng (HMGD = NULL).
    -- cif là UNIQUE nên tối đa 1 dòng; nếu dữ liệu hỏng sinh nhiều dòng,
    -- MySQL báo lỗi 1172 và lỗi đó được ném ra, không bị che.
    SET v_not_found = 0;
    SELECT k.danh_muc_hmgd_id, (h.id IS NOT NULL), h.thoi_han
      INTO v_hmgd_id, v_hmgd_ton_tai, v_thoi_han
      FROM khach_hang k
      LEFT JOIN danh_muc_hmgd h ON h.id = k.danh_muc_hmgd_id
     WHERE k.cif = v_cif
       FOR SHARE;

    IF v_not_found = 1 THEN
        SET p_ma_loi = 'CIF_KHONG_TON_TAI', p_ly_do = CONCAT('CIF không tồn tại: ', v_cif);
        LEAVE sp;
    END IF;

    IF v_hmgd_id IS NULL THEN
        SET p_ma_loi = 'CHUA_GAN_HMGD', p_ly_do = 'Khách hàng chưa được gán HMGD';
        LEAVE sp;
    END IF;

    IF v_hmgd_ton_tai = 0 THEN
        SET p_ma_loi = 'HMGD_KHONG_TON_TAI',
            p_ly_do  = CONCAT('HMGD không tồn tại: id = ', v_hmgd_id);
        LEAVE sp;
    END IF;

    IF v_thoi_han IS NULL THEN
        SET p_ma_loi = 'HMGD_THIEU_DU_LIEU', p_ly_do = 'HMGD không có thời hạn';
        LEAVE sp;
    END IF;

    -- ---------- 4. So sánh theo ngày ----------
    IF v_thoi_han >= DATE(p_ngay_dat_lenh) THEN
        SET p_ket_qua = 'PASS', p_ma_loi = 'OK', p_ly_do = 'Trong thời hạn HMGD';
    ELSE
        SET p_ma_loi = 'QUA_THOI_HAN',
            p_ly_do  = CONCAT('Quá thời hạn HMGD (hết hạn ngày ',
                              DATE_FORMAT(v_thoi_han, '%Y-%m-%d'), ')');
    END IF;
END sp $$

-- -----------------------------------------------------
-- SP2: CHECK HẠN MỨC GIAO DỊCH
--   TGD + Giá trị giao dịch <= Hạn mức => PASS
--   TGD + Giá trị giao dịch >  Hạn mức => FAIL
--
--   p_gia_tri_giao_dich là DECIMAL(65,30), KHÔNG phải DECIMAL(20,0):
--   nếu dùng DECIMAL(20,0), giá trị 1000.5 bị MySQL làm tròn thành 1001
--   TRƯỚC khi procedure chạy, và procedure không thể biết đã có phần lẻ.
--   Với DECIMAL(65,30), procedure tự kiểm tra phần lẻ và miền giá trị,
--   rồi mới chuyển về DECIMAL(20,0).
--   Giới hạn: phần lẻ dài hơn 30 chữ số vẫn bị làm tròn khi gán tham số;
--   phần nguyên dài hơn 35 chữ số gây lỗi 1264 trước khi procedure chạy.
--
--   TGD NULL: schema đã chặn (NOT NULL DEFAULT 0); IFNULL chỉ để phòng thủ.
-- -----------------------------------------------------
DROP PROCEDURE IF EXISTS sp_check_han_muc $$
CREATE PROCEDURE sp_check_han_muc(
    IN  p_cif                VARCHAR(255),
    IN  p_gia_tri_giao_dich  DECIMAL(65,30),
    OUT p_ket_qua            VARCHAR(4),
    OUT p_ma_loi             VARCHAR(100),
    OUT p_ly_do              VARCHAR(255)
)
sp: BEGIN
    -- Giá trị lớn nhất của DECIMAL(20,0)
    DECLARE c_gia_tri_max    DECIMAL(20,0)   DEFAULT 99999999999999999999;
    DECLARE v_cif            VARCHAR(50)     DEFAULT NULL;
    DECLARE v_gia_tri        DECIMAL(20,0)   DEFAULT NULL;
    DECLARE v_hmgd_id        BIGINT UNSIGNED DEFAULT NULL;
    DECLARE v_hmgd_ton_tai   TINYINT         DEFAULT 0;
    DECLARE v_tgd            DECIMAL(20,0)   DEFAULT NULL;
    DECLARE v_han_muc        DECIMAL(20,0)   DEFAULT NULL;
    DECLARE v_not_found      TINYINT         DEFAULT 0;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_not_found = 1;

    SET p_ket_qua = 'FAIL', p_ma_loi = NULL, p_ly_do = NULL;

    -- ---------- 1. Kiểm tra CIF ----------
    IF p_cif IS NULL OR NOT REGEXP_LIKE(p_cif, '[^[:space:]]') THEN
        SET p_ma_loi = 'CIF_TRONG', p_ly_do = 'CIF không được để trống';
        LEAVE sp;
    END IF;

    IF CHAR_LENGTH(p_cif) > 50 THEN
        SET p_ma_loi = 'CIF_QUA_DAI', p_ly_do = 'CIF dài quá 50 ký tự';
        LEAVE sp;
    END IF;

    IF REGEXP_LIKE(p_cif, '[^A-Za-z0-9_-]', 'c') THEN
        SET p_ma_loi = 'CIF_KHONG_HOP_LE',
            p_ly_do  = 'CIF chỉ được chứa chữ, số, _ và -, không có khoảng trắng';
        LEAVE sp;
    END IF;

    SET v_cif = UPPER(p_cif);

    -- ---------- 2. Kiểm tra giá trị giao dịch ----------
    IF p_gia_tri_giao_dich IS NULL THEN
        SET p_ma_loi = 'GIA_TRI_TRONG', p_ly_do = 'Giá trị giao dịch không được để trống';
        LEAVE sp;
    END IF;

    IF p_gia_tri_giao_dich <= 0 THEN
        SET p_ma_loi = 'GIA_TRI_KHONG_DUONG', p_ly_do = 'Giá trị giao dịch phải lớn hơn 0';
        LEAVE sp;
    END IF;

    IF p_gia_tri_giao_dich <> TRUNCATE(p_gia_tri_giao_dich, 0) THEN
        SET p_ma_loi = 'GIA_TRI_CO_PHAN_LE',
            p_ly_do  = 'Giá trị giao dịch VND phải là số nguyên đồng';
        LEAVE sp;
    END IF;

    IF p_gia_tri_giao_dich > c_gia_tri_max THEN
        SET p_ma_loi = 'GIA_TRI_VUOT_MIEN',
            p_ly_do  = 'Giá trị giao dịch vượt miền DECIMAL(20,0)';
        LEAVE sp;
    END IF;

    SET v_gia_tri = p_gia_tri_giao_dich;

    -- ---------- 3. Đọc TGD + hạn mức (một câu, locking read) ----------
    SET v_not_found = 0;
    SELECT IFNULL(k.tgd, 0), k.danh_muc_hmgd_id, (h.id IS NOT NULL), h.gia_tri
      INTO v_tgd, v_hmgd_id, v_hmgd_ton_tai, v_han_muc
      FROM khach_hang k
      LEFT JOIN danh_muc_hmgd h ON h.id = k.danh_muc_hmgd_id
     WHERE k.cif = v_cif
       FOR SHARE;

    IF v_not_found = 1 THEN
        SET p_ma_loi = 'CIF_KHONG_TON_TAI', p_ly_do = CONCAT('CIF không tồn tại: ', v_cif);
        LEAVE sp;
    END IF;

    IF v_hmgd_id IS NULL THEN
        SET p_ma_loi = 'CHUA_GAN_HMGD', p_ly_do = 'Khách hàng chưa được gán HMGD';
        LEAVE sp;
    END IF;

    IF v_hmgd_ton_tai = 0 THEN
        SET p_ma_loi = 'HMGD_KHONG_TON_TAI',
            p_ly_do  = CONCAT('HMGD không tồn tại: id = ', v_hmgd_id);
        LEAVE sp;
    END IF;

    IF v_han_muc IS NULL THEN
        SET p_ma_loi = 'HMGD_THIEU_DU_LIEU', p_ly_do = 'HMGD không có hạn mức';
        LEAVE sp;
    END IF;

    -- ---------- 4. TGD + Giá trị giao dịch <= Hạn mức ----------
    -- Phép cộng hai DECIMAL(20,0) cho kết quả DECIMAL có độ chính xác lớn hơn,
    -- nên phép so sánh không bị tràn số.
    IF v_tgd + v_gia_tri <= v_han_muc THEN
        SET p_ket_qua = 'PASS', p_ma_loi = 'OK', p_ly_do = 'Trong hạn mức';
    ELSE
        SET p_ma_loi = 'VUOT_HAN_MUC',
            p_ly_do  = CONCAT('Vượt hạn mức: TGD ', v_tgd,
                              ' + giá trị ', v_gia_tri,
                              ' = ', v_tgd + v_gia_tri,
                              ' > hạn mức ', v_han_muc);
    END IF;
END sp $$

-- -----------------------------------------------------
-- SP3: CHECK THỜI HẠN + HẠN MỨC, TẠO HOẶC HỦY LỆNH
--   TH1: PASS, PASS            => YES, tạo lệnh + cộng TGD đúng 1 lần
--   TH2: có ít nhất một FAIL   => NO, không tạo lệnh, không đổi TGD
--   Mã lệnh đã có, cùng CIF + giá trị + thời điểm => YES / DA_GHI_NHAN
--     (request gửi lại; không tạo lệnh mới, không cộng TGD lần 2)
--   Mã lệnh đã có, khác dữ liệu => NO / XUNG_DOT_MA_LENH
--
--   HỢP ĐỒNG TRANSACTION: procedure TỰ quản lý transaction.
--   Bên gọi PHẢI dùng autocommit = 1 và KHÔNG có transaction đang mở.
--   - autocommit = 0 (ví dụ Spring @Transactional): bị từ chối bằng lỗi SQL
--     45000 / 1644, transaction của bên gọi được giữ nguyên.
--   - START TRANSACTION trước khi CALL (autocommit = 1): MySQL không có cách
--     phát hiện đáng tin cậy. START TRANSACTION bên trong procedure sẽ
--     COMMIT NGẦM transaction đó. Đây là vi phạm hợp đồng, xem README.
--
--   Thứ tự xử lý:
--     0. Kiểm tra hợp đồng transaction
--     1. Kiểm tra đầu vào, chuẩn hóa UPPER       (ngoài transaction)
--     2. Kiểm tra CIF tồn tại                     (ngoài transaction)
--     3. START TRANSACTION
--     4. Khóa khách hàng FOR UPDATE      (TRƯỚC khi đọc TGD)
--     5. Khóa HMGD FOR SHARE             (thứ tự khóa: khách hàng -> HMGD)
--     6. Kiểm tra mã lệnh đã tồn tại (idempotency)
--     7. CALL SP1, SP2
--     8. PASS-PASS: INSERT lệnh + UPDATE TGD -> COMMIT
--        Có FAIL  : ROLLBACK
--
--   Kết quả trả qua tham số OUT (không còn SELECT result set):
--     p_ket_qua   : 'YES' | 'NO'
--     p_ma_loi    : 'OK' | 'DA_GHI_NHAN' | mã lỗi nghiệp vụ
--                   (nhiều mã nối bằng dấu phẩy, vd 'QUA_THOI_HAN,VUOT_HAN_MUC')
--     p_thong_bao : mô tả cho người đọc
--   Khi có lỗi SQL, các tham số OUT KHÔNG được gán; bên gọi phải xử lý exception.
-- -----------------------------------------------------
DROP PROCEDURE IF EXISTS sp_dat_lenh $$
CREATE PROCEDURE sp_dat_lenh(
    IN  p_cif                VARCHAR(255),
    IN  p_ma_lenh            VARCHAR(255),
    IN  p_gia_tri_giao_dich  DECIMAL(65,30),
    IN  p_ngay_dat_lenh      DATETIME(3),
    OUT p_ket_qua            VARCHAR(3),
    OUT p_ma_loi             VARCHAR(100),
    OUT p_thong_bao          VARCHAR(600)
)
BEGIN
    DECLARE c_gia_tri_max     DECIMAL(20,0)   DEFAULT 99999999999999999999;
    DECLARE v_cif             VARCHAR(50)     DEFAULT NULL;
    DECLARE v_ma_lenh         VARCHAR(50)     DEFAULT NULL;
    DECLARE v_gia_tri         DECIMAL(20,0)   DEFAULT NULL;
    DECLARE v_trx_cua_minh    TINYINT         DEFAULT 0;   -- 1 = transaction do procedure này mở
    DECLARE v_not_found       TINYINT         DEFAULT 0;
    DECLARE v_trung_ma_lenh   TINYINT         DEFAULT 0;
    DECLARE v_dem             INT             DEFAULT 0;
    DECLARE v_tgd_khoa        DECIMAL(20,0)   DEFAULT NULL;
    DECLARE v_hmgd_id         BIGINT UNSIGNED DEFAULT NULL;
    DECLARE v_hmgd_khoa       BIGINT UNSIGNED DEFAULT NULL;
    DECLARE v_l_cif           VARCHAR(50)     DEFAULT NULL;
    DECLARE v_l_gia_tri       DECIMAL(20,0)   DEFAULT NULL;
    DECLARE v_l_ngay          DATETIME(3)     DEFAULT NULL;
    DECLARE v_kq_th, v_kq_hm  VARCHAR(4)      DEFAULT NULL;
    DECLARE v_ma_th, v_ma_hm  VARCHAR(100)    DEFAULT NULL;
    DECLARE v_ld_th, v_ld_hm  VARCHAR(255)    DEFAULT NULL;

    -- SELECT ... INTO không có dòng: chỉ bật cờ (SQLSTATE '02000').
    -- Cờ được reset ngay trước mỗi SELECT ... INTO cần kiểm tra.
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_not_found = 1;

    -- Mọi lỗi SQL (giống catch trong Java):
    -- chỉ ROLLBACK transaction do procedure này mở (không đụng vào
    -- transaction của bên gọi), rồi ném lỗi gốc ra ngoài.
    -- Lỗi 1062 khi INSERT lệnh được bắt riêng ở block 'ghi_lenh' bên dưới;
    -- handler ở block trong được ưu tiên, nên không lọt ra handler này.
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        IF v_trx_cua_minh = 1 THEN
            ROLLBACK;
            SET v_trx_cua_minh = 0;
        END IF;
        RESIGNAL;
    END;

    SET p_ket_qua = 'NO', p_ma_loi = NULL, p_thong_bao = NULL;

    -- ---------- 0. Hợp đồng transaction ----------
    IF @@autocommit = 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'sp_dat_lenh tu quan ly transaction: caller phai dung autocommit = 1';
    END IF;

    xu_ly: BEGIN
        -- ---------- 1a. CIF ----------
        IF p_cif IS NULL OR NOT REGEXP_LIKE(p_cif, '[^[:space:]]') THEN
            SET p_ma_loi = 'CIF_TRONG', p_thong_bao = 'CIF không được để trống';
            LEAVE xu_ly;
        END IF;

        IF CHAR_LENGTH(p_cif) > 50 THEN
            SET p_ma_loi = 'CIF_QUA_DAI', p_thong_bao = 'CIF dài quá 50 ký tự';
            LEAVE xu_ly;
        END IF;

        IF REGEXP_LIKE(p_cif, '[^A-Za-z0-9_-]', 'c') THEN
            SET p_ma_loi     = 'CIF_KHONG_HOP_LE',
                p_thong_bao  = 'CIF chỉ được chứa chữ, số, _ và -, không có khoảng trắng';
            LEAVE xu_ly;
        END IF;

        -- ---------- 1b. Mã lệnh ----------
        IF p_ma_lenh IS NULL OR NOT REGEXP_LIKE(p_ma_lenh, '[^[:space:]]') THEN
            SET p_ma_loi = 'MA_LENH_TRONG', p_thong_bao = 'Mã lệnh không được để trống';
            LEAVE xu_ly;
        END IF;

        IF CHAR_LENGTH(p_ma_lenh) > 50 THEN
            SET p_ma_loi = 'MA_LENH_QUA_DAI', p_thong_bao = 'Mã lệnh dài quá 50 ký tự';
            LEAVE xu_ly;
        END IF;

        IF REGEXP_LIKE(p_ma_lenh, '[^A-Za-z0-9_-]', 'c') THEN
            SET p_ma_loi     = 'MA_LENH_KHONG_HOP_LE',
                p_thong_bao  = 'Mã lệnh chỉ được chứa chữ, số, _ và -, không có khoảng trắng';
            LEAVE xu_ly;
        END IF;

        -- ---------- 1c. Giá trị giao dịch ----------
        IF p_gia_tri_giao_dich IS NULL THEN
            SET p_ma_loi = 'GIA_TRI_TRONG', p_thong_bao = 'Giá trị giao dịch không được để trống';
            LEAVE xu_ly;
        END IF;

        IF p_gia_tri_giao_dich <= 0 THEN
            SET p_ma_loi = 'GIA_TRI_KHONG_DUONG', p_thong_bao = 'Giá trị giao dịch phải lớn hơn 0';
            LEAVE xu_ly;
        END IF;

        IF p_gia_tri_giao_dich <> TRUNCATE(p_gia_tri_giao_dich, 0) THEN
            SET p_ma_loi     = 'GIA_TRI_CO_PHAN_LE',
                p_thong_bao  = 'Giá trị giao dịch VND phải là số nguyên đồng';
            LEAVE xu_ly;
        END IF;

        IF p_gia_tri_giao_dich > c_gia_tri_max THEN
            SET p_ma_loi     = 'GIA_TRI_VUOT_MIEN',
                p_thong_bao  = 'Giá trị giao dịch vượt miền DECIMAL(20,0)';
            LEAVE xu_ly;
        END IF;

        -- ---------- 1d. Ngày đặt lệnh ----------
        IF p_ngay_dat_lenh IS NULL THEN
            SET p_ma_loi = 'NGAY_TRONG', p_thong_bao = 'Ngày đặt lệnh không được để trống';
            LEAVE xu_ly;
        END IF;

        IF p_ngay_dat_lenh < '1000-01-01 00:00:00.000' THEN
            SET p_ma_loi = 'NGAY_KHONG_HOP_LE', p_thong_bao = 'Ngày đặt lệnh không hợp lệ';
            LEAVE xu_ly;
        END IF;

        -- ---------- 1e. Chuẩn hóa ----------
        SET v_cif     = UPPER(p_cif);
        SET v_ma_lenh = UPPER(p_ma_lenh);
        SET v_gia_tri = p_gia_tri_giao_dich;

        -- ---------- 2. CIF có tồn tại không (trước khi FOR UPDATE) ----------
        -- COUNT(*) luôn trả về đúng 1 dòng nên không bao giờ NOT FOUND.
        SELECT COUNT(*) INTO v_dem
          FROM khach_hang
         WHERE cif = v_cif;

        IF v_dem = 0 THEN
            SET p_ma_loi = 'CIF_KHONG_TON_TAI', p_thong_bao = CONCAT('CIF không tồn tại: ', v_cif);
            LEAVE xu_ly;
        END IF;

        -- ---------- 3. Bắt đầu transaction ----------
        START TRANSACTION;
        SET v_trx_cua_minh = 1;

        -- ---------- 4. Khóa khách hàng TRƯỚC khi đọc TGD ----------
        -- Request khác cho cùng CIF phải chờ ở đây tới khi transaction này
        -- COMMIT/ROLLBACK => không thể có 2 lệnh cùng PASS rồi cùng vượt hạn mức.
        -- Khóa này cũng chặn việc đổi HMGD của khách hàng trong lúc đặt lệnh.
        SET v_not_found = 0;
        SELECT tgd, danh_muc_hmgd_id
          INTO v_tgd_khoa, v_hmgd_id
          FROM khach_hang
         WHERE cif = v_cif
           FOR UPDATE;

        IF v_not_found = 1 THEN
            -- Khách hàng bị xóa giữa bước 2 và bước 4
            ROLLBACK;
            SET v_trx_cua_minh = 0;
            SET p_ma_loi = 'CIF_KHONG_TON_TAI', p_thong_bao = CONCAT('CIF không tồn tại: ', v_cif);
            LEAVE xu_ly;
        END IF;

        -- ---------- 5. Khóa HMGD (FOR SHARE) ----------
        -- Giữ khóa chia sẻ tới khi kết thúc: không ai sửa được hạn mức/thời hạn
        -- của HMGD này trong lúc đặt lệnh, nên SP1 và SP2 đọc cùng một trạng
        -- thái HMGD. Nhiều lệnh dùng chung HMGD vẫn chạy song song (khóa S
        -- tương thích với nhau). Không tìm thấy => SP1/SP2 trả HMGD_KHONG_TON_TAI.
        IF v_hmgd_id IS NOT NULL THEN
            SET v_not_found = 0;
            SELECT id INTO v_hmgd_khoa
              FROM danh_muc_hmgd
             WHERE id = v_hmgd_id
               FOR SHARE;
        END IF;

        -- ---------- 6. Idempotency: mã lệnh đã tồn tại chưa ----------
        -- Đọc thường (consistent read), chạy SAU các khóa nên thấy mọi lệnh
        -- đã COMMIT trước đó của cùng CIF. Lệnh của CIF khác COMMIT sau thời
        -- điểm này sẽ bị chặn ở bước INSERT bằng UNIQUE (lỗi 1062).
        -- Không dùng FOR SHARE ở đây để tránh gap lock gây deadlock giữa hai
        -- request khác CIF cùng chèn một mã lệnh mới.
        SET v_not_found = 0;
        SELECT cif, gia_tri_giao_dich, ngay_dat_lenh
          INTO v_l_cif, v_l_gia_tri, v_l_ngay
          FROM lenh
         WHERE ma_lenh = v_ma_lenh;

        IF v_not_found = 0 THEN
            ROLLBACK;
            SET v_trx_cua_minh = 0;

            IF v_l_cif = v_cif
               AND v_l_gia_tri = v_gia_tri
               AND v_l_ngay = p_ngay_dat_lenh THEN
                SET p_ket_qua   = 'YES',
                    p_ma_loi    = 'DA_GHI_NHAN',
                    p_thong_bao = CONCAT('Lệnh ', v_ma_lenh,
                                         ' đã được ghi nhận trước đó; không tạo thêm, không cộng TGD lần nữa');
            ELSE
                SET p_ma_loi    = 'XUNG_DOT_MA_LENH',
                    p_thong_bao = CONCAT('Mã lệnh ', v_ma_lenh,
                                         ' đã dùng cho một lệnh khác (khác CIF, giá trị hoặc thời điểm)');
            END IF;
            LEAVE xu_ly;
        END IF;

        -- ---------- 7. Check thời hạn và hạn mức ----------
        CALL sp_check_thoi_han(v_cif, p_ngay_dat_lenh, v_kq_th, v_ma_th, v_ld_th);
        CALL sp_check_han_muc(v_cif, v_gia_tri,       v_kq_hm, v_ma_hm, v_ld_hm);

        -- ---------- 8. Quyết định ----------
        IF v_kq_th = 'PASS' AND v_kq_hm = 'PASS' THEN
            -- TH1: tạo lệnh.
            -- Handler 1062 chỉ có hiệu lực trong block này (chỉ cho câu INSERT),
            -- nên không che lỗi 1062 ở chỗ khác.
            ghi_lenh: BEGIN
                DECLARE EXIT HANDLER FOR 1062 SET v_trung_ma_lenh = 1;

                INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh)
                VALUES (v_ma_lenh, v_cif, v_gia_tri, p_ngay_dat_lenh);
            END ghi_lenh;

            IF v_trung_ma_lenh = 1 THEN
                -- Request khác (CIF khác) vừa COMMIT cùng mã lệnh sau bước 6
                ROLLBACK;
                SET v_trx_cua_minh = 0;
                SET p_ma_loi    = 'XUNG_DOT_MA_LENH',
                    p_thong_bao = CONCAT('Mã lệnh ', v_ma_lenh, ' vừa được một giao dịch khác sử dụng');
                LEAVE xu_ly;
            END IF;

            -- Cộng dồn TGD: câu DUY NHẤT trong hệ thống cập nhật TGD
            UPDATE khach_hang
               SET tgd = tgd + v_gia_tri
             WHERE cif = v_cif;

            -- Phải cập nhật đúng 1 dòng; nếu không => lỗi SQL, ROLLBACK cả INSERT
            IF ROW_COUNT() <> 1 THEN
                SIGNAL SQLSTATE '45000'
                    SET MESSAGE_TEXT = 'Cap nhat TGD khong dung 1 dong, da hoan tac';
            END IF;

            COMMIT;
            SET v_trx_cua_minh = 0;

            SET p_ket_qua = 'YES', p_ma_loi = 'OK', p_thong_bao = 'Tạo lệnh thành công';
        ELSE
            -- TH2: hủy lệnh, không ghi gì vào database
            ROLLBACK;
            SET v_trx_cua_minh = 0;

            -- Gộp mã và lý do của các điều kiện FAIL (bỏ trùng, vd CHUA_GAN_HMGD)
            SET p_ma_loi = CONCAT_WS(',',
                    IF(v_kq_th = 'FAIL', v_ma_th, NULL),
                    IF(v_kq_hm = 'FAIL' AND NOT (v_kq_th = 'FAIL' AND v_ma_hm = v_ma_th),
                       v_ma_hm, NULL));
            SET p_thong_bao = CONCAT('Hủy lệnh: ', CONCAT_WS('; ',
                    IF(v_kq_th = 'FAIL', v_ld_th, NULL),
                    IF(v_kq_hm = 'FAIL' AND NOT (v_kq_th = 'FAIL' AND v_ma_hm = v_ma_th),
                       v_ld_hm, NULL)));
        END IF;
    END xu_ly;
END $$

-- Trả dấu kết thúc câu lệnh về lại ;
DELIMITER ;
