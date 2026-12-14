-- =====================================================
-- 03_test.sql
-- Kiểm thử cho 3 stored procedure.
-- Chạy file này SAU 02_procedures.sql. Chạy lại bao nhiêu lần cũng được:
-- dữ liệu được reset ở đầu file.
--
-- CẦN quyền (chạy bằng root là đủ):
--   - PROCESS: đọc information_schema.innodb_trx để kiểm tra transaction
--     còn mở sau mỗi test.
--   - TRIGGER (và SUPER/SET_USER_ID nếu bật binlog): tạo trigger giả lập lỗi.
--
-- Cấu trúc:
--   Phần A, B, C, E, Z : TỰ ĐỘNG. Chạy cả file bằng F9 trong 1 session.
--                         Kết quả nằm trong bảng test_ket_qua, cột danh_gia
--                         phải toàn 'OK'. Hai tab kết quả cuối là tổng hợp.
--   Phần D              : THỦ CÔNG, cần 2-3 session HeidiSQL. Nằm ở cuối
--                         file, đang được comment lại.
--
-- Mỗi test tự động của sp_dat_lenh kiểm tra cùng lúc:
--   1. Kết quả (YES/NO + mã lỗi) hoặc mã lỗi SQL có đúng kỳ vọng không.
--   2. Có lệnh mới được tạo không (so_lenh_moi).
--   3. TGD có thay đổi đúng không (tgd_truoc, tgd_sau):
--      YES:OK  => đúng 1 lệnh mới và TGD tăng đúng bằng giá trị giao dịch
--                 (không cộng 2 lần).
--      Khác    => không có lệnh mới và TGD không đổi (không ghi dở dang).
--   4. Còn transaction/khóa chưa giải phóng không (con_trx = 0).
--
-- Cột ky_vong có thể có nhiều đáp án, ngăn bằng '|'. Chỉ dùng cho các lỗi
-- chuyển đổi kiểu mà mã lỗi MySQL có thể khác nhau tùy phiên bản.
-- =====================================================

SET NAMES utf8mb4;
SET SESSION sql_mode = 'ONLY_FULL_GROUP_BY,STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION';
SET autocommit = 1;
SET @hmgd_test_loi = NULL;

USE hmgd_db;

-- =====================================================
-- 0. CHUẨN BỊ
-- =====================================================

-- ---------- Reset dữ liệu ----------
SET FOREIGN_KEY_CHECKS = 0;
TRUNCATE TABLE lenh;
TRUNCATE TABLE khach_hang;
TRUNCATE TABLE danh_muc_hmgd;
SET FOREIGN_KEY_CHECKS = 1;

-- ---------- Dữ liệu mẫu (VND) ----------
INSERT INTO danh_muc_hmgd (id, gia_tri, thoi_han) VALUES
    (1, 100000000, '2026-12-31'),   -- dùng cho phần A, B, C
    (2, 100000000, '2099-12-31'),   -- dùng cho phần D, E (còn hạn rất lâu)
    (3, 100000000, '2026-01-01');   -- đã hết hạn, dùng cho test D5

-- CIF001: đã giao dịch 80.000.000, HMGD 1
-- CIF003: chưa gán HMGD
-- CIF004, CIF005: dành riêng cho test đồng thời (phần D), HMGD 2
-- CIF006: dành riêng cho test giả lập lỗi (phần E), HMGD 2
-- CIF008: dành riêng cho D8 (bị xóa giữa chừng), HMGD 2
INSERT INTO khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id) VALUES
    ('KH001', 'CIF001', 80000000, 1),
    ('KH003', 'CIF003', 0,        NULL),
    ('KH004', 'CIF004', 0,        2),
    ('KH005', 'CIF005', 0,        2),
    ('KH006', 'CIF006', 0,        2),
    ('KH008', 'CIF008', 0,        2);   -- dành riêng cho D8 (chưa có lệnh, xóa được)

-- CIF002: khách mới, không ghi TGD => DEFAULT 0
INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES
    ('KH002', 'CIF002', 1);

-- CIF007: trỏ tới HMGD id = 999 KHÔNG tồn tại.
-- Khóa ngoại bình thường chặn trường hợp này; tắt tạm để tạo dữ liệu hỏng
-- và kiểm tra nhánh phòng thủ HMGD_KHONG_TON_TAI.
SET FOREIGN_KEY_CHECKS = 0;
INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES
    ('KH007', 'CIF007', 999);
SET FOREIGN_KEY_CHECKS = 1;

-- ---------- Bảng ghi kết quả test ----------
DROP TABLE IF EXISTS test_ket_qua;
CREATE TABLE test_ket_qua (
    id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    ma_test      VARCHAR(50)   NOT NULL,
    mo_ta        VARCHAR(255)  NOT NULL,   -- mục đích kiểm thử
    dau_vao      VARCHAR(300)  NULL,       -- dữ liệu đầu vào
    ky_vong      VARCHAR(200)  NOT NULL,
    thuc_te      VARCHAR(200)  NULL,
    danh_gia     VARCHAR(3)    NOT NULL,
    thong_bao    VARCHAR(600)  NULL,
    so_lenh_moi  INT           NULL,
    tgd_truoc    DECIMAL(20,0) NULL,
    tgd_sau      DECIMAL(20,0) NULL,
    con_trx      INT           NULL
) ENGINE = InnoDB;

DELIMITER $$

-- ---------- Trigger giả lập lỗi (chỉ dùng cho test) ----------
-- Chỉ kích hoạt khi biến session @hmgd_test_loi được đặt đúng giá trị.
-- Bình thường @hmgd_test_loi = NULL nên trigger không làm gì.
-- Bị xóa ở cuối file.
DROP TRIGGER IF EXISTS trg_test_loi_insert_lenh $$
CREATE TRIGGER trg_test_loi_insert_lenh
BEFORE INSERT ON lenh FOR EACH ROW
BEGIN
    IF @hmgd_test_loi = 'INSERT_LENH' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'TEST: loi gia lap khi INSERT lenh';
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_test_loi_truoc_update_tgd $$
CREATE TRIGGER trg_test_loi_truoc_update_tgd
BEFORE UPDATE ON khach_hang FOR EACH ROW
BEGIN
    IF @hmgd_test_loi = 'TRUOC_UPDATE_TGD' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'TEST: loi gia lap sau INSERT, truoc UPDATE TGD';
    END IF;
END $$

DROP TRIGGER IF EXISTS trg_test_loi_sau_update_tgd $$
CREATE TRIGGER trg_test_loi_sau_update_tgd
AFTER UPDATE ON khach_hang FOR EACH ROW
BEGIN
    IF @hmgd_test_loi = 'SAU_UPDATE_TGD' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'TEST: loi gia lap sau UPDATE TGD, truoc COMMIT';
    END IF;
END $$

-- ---------- Procedure hỗ trợ test ----------
-- Tham số kiểu TEXT để có thể truyền cả giá trị sai kiểu ('abc' cho số,
-- '2026-02-30' cho ngày...). Việc chuyển đổi diễn ra khi gọi procedure
-- thật, lỗi (nếu có) được bắt ở block 'goi' và ghi lại mã lỗi SQL.

-- Hiển thị đầu vào cho dễ đọc: NULL, ký tự điều khiển và NBSP được ghi rõ.
DROP PROCEDURE IF EXISTS t_hien_thi $$
CREATE PROCEDURE t_hien_thi(IN p TEXT, OUT p_ra VARCHAR(200))
BEGIN
    DECLARE v TEXT;
    IF p IS NULL THEN
        SET p_ra = 'NULL';
    ELSE
        SET v = p;
        SET v = REPLACE(v, CONVERT(X'09'   USING utf8mb4) COLLATE utf8mb4_0900_bin, '<TAB>');
        SET v = REPLACE(v, CONVERT(X'0A'   USING utf8mb4) COLLATE utf8mb4_0900_bin, '<LF>');
        SET v = REPLACE(v, CONVERT(X'0B'   USING utf8mb4) COLLATE utf8mb4_0900_bin, '<VT>');
        SET v = REPLACE(v, CONVERT(X'0D'   USING utf8mb4) COLLATE utf8mb4_0900_bin, '<CR>');
        SET v = REPLACE(v, CONVERT(X'C2A0' USING utf8mb4) COLLATE utf8mb4_0900_bin, '<NBSP>');
        IF CHAR_LENGTH(v) > 40 THEN
            SET p_ra = CONCAT('''', LEFT(v, 12), '...'' (', CHAR_LENGTH(p), ' ký tự)');
        ELSE
            SET p_ra = CONCAT('''', v, '''');
        END IF;
    END IF;
END $$

-- Chụp trạng thái toàn bộ dữ liệu nghiệp vụ, để phát hiện mọi thay đổi
-- ngoài ý muốn (kể cả TGD của khách KHÁC bị cộng nhầm).
DROP PROCEDURE IF EXISTS t_anh_chup $$
CREATE PROCEDURE t_anh_chup(
    OUT p_so_lenh   INT,
    OUT p_tong_tgd  DECIMAL(30,0),
    OUT p_so_khach  INT,
    OUT p_chu_ky    VARCHAR(100)
)
BEGIN
    SET p_so_lenh  = (SELECT COUNT(*) FROM lenh);
    SET p_tong_tgd = (SELECT IFNULL(SUM(tgd), 0) FROM khach_hang);
    SET p_so_khach = (SELECT COUNT(*) FROM khach_hang);
    -- Chữ ký của danh mục HMGD và việc gán HMGD cho khách hàng
    SET p_chu_ky   = CONCAT(
        (SELECT CONCAT(COUNT(*), '/', IFNULL(SUM(gia_tri), 0), '/',
                       IFNULL(SUM(TO_DAYS(thoi_han)), 0)) FROM danh_muc_hmgd), '#',
        (SELECT IFNULL(SUM(IFNULL(danh_muc_hmgd_id, 0) * id), 0) FROM khach_hang));
END $$

DROP PROCEDURE IF EXISTS t_check_thoi_han $$
CREATE PROCEDURE t_check_thoi_han(
    IN p_ma_test  VARCHAR(50),
    IN p_mo_ta    VARCHAR(255),
    IN p_cif      TEXT,
    IN p_ngay     TEXT,
    IN p_ky_vong  VARCHAR(200)
)
BEGIN
    DECLARE v_kq       VARCHAR(4)   DEFAULT NULL;
    DECLARE v_ma       VARCHAR(100) DEFAULT NULL;
    DECLARE v_ld       VARCHAR(255) DEFAULT NULL;
    DECLARE v_loi_sql  TINYINT      DEFAULT 0;
    DECLARE v_errno    INT          DEFAULT NULL;
    DECLARE v_msg      VARCHAR(600) DEFAULT NULL;
    DECLARE v_thuc_te  VARCHAR(200) DEFAULT NULL;
    DECLARE v_a, v_b   VARCHAR(200) DEFAULT NULL;
    DECLARE v_l1, v_k1, v_l2, v_k2 INT DEFAULT NULL;
    DECLARE v_t1, v_t2 DECIMAL(30,0) DEFAULT NULL;
    DECLARE v_c1, v_c2 VARCHAR(100) DEFAULT NULL;

    CALL t_hien_thi(p_cif, v_a);
    CALL t_hien_thi(p_ngay, v_b);
    CALL t_anh_chup(v_l1, v_t1, v_k1, v_c1);

    goi: BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
            GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
            SET v_loi_sql = 1;
        END;
        CALL sp_check_thoi_han(p_cif, p_ngay, v_kq, v_ma, v_ld);
    END goi;

    CALL t_anh_chup(v_l2, v_t2, v_k2, v_c2);

    SET v_thuc_te = IF(v_loi_sql = 1,
                       CONCAT('SQL_ERROR:', v_errno),
                       CONCAT(IFNULL(v_kq, 'NULL'), ':', IFNULL(v_ma, 'NULL')));

    -- SP1 chỉ đọc: dữ liệu phải giữ nguyên
    INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia, thong_bao)
    VALUES (p_ma_test, p_mo_ta, CONCAT('cif=', v_a, ', ngay=', v_b), p_ky_vong, v_thuc_te,
            IF(LOCATE(CONCAT('|', v_thuc_te, '|'), CONCAT('|', p_ky_vong, '|')) > 0
               AND v_l1 = v_l2 AND v_t1 = v_t2 AND v_k1 = v_k2 AND v_c1 = v_c2, 'OK', 'SAI'),
            IF(v_loi_sql = 1, v_msg, v_ld));
END $$

DROP PROCEDURE IF EXISTS t_check_han_muc $$
CREATE PROCEDURE t_check_han_muc(
    IN p_ma_test  VARCHAR(50),
    IN p_mo_ta    VARCHAR(255),
    IN p_cif      TEXT,
    IN p_gia_tri  TEXT,
    IN p_ky_vong  VARCHAR(200)
)
BEGIN
    DECLARE v_kq       VARCHAR(4)   DEFAULT NULL;
    DECLARE v_ma       VARCHAR(100) DEFAULT NULL;
    DECLARE v_ld       VARCHAR(255) DEFAULT NULL;
    DECLARE v_loi_sql  TINYINT      DEFAULT 0;
    DECLARE v_errno    INT          DEFAULT NULL;
    DECLARE v_msg      VARCHAR(600) DEFAULT NULL;
    DECLARE v_thuc_te  VARCHAR(200) DEFAULT NULL;
    DECLARE v_a, v_b   VARCHAR(200) DEFAULT NULL;
    DECLARE v_l1, v_k1, v_l2, v_k2 INT DEFAULT NULL;
    DECLARE v_t1, v_t2 DECIMAL(30,0) DEFAULT NULL;
    DECLARE v_c1, v_c2 VARCHAR(100) DEFAULT NULL;

    CALL t_hien_thi(p_cif, v_a);
    CALL t_hien_thi(p_gia_tri, v_b);
    CALL t_anh_chup(v_l1, v_t1, v_k1, v_c1);

    goi: BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
            GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
            SET v_loi_sql = 1;
        END;
        CALL sp_check_han_muc(p_cif, p_gia_tri, v_kq, v_ma, v_ld);
    END goi;

    CALL t_anh_chup(v_l2, v_t2, v_k2, v_c2);

    SET v_thuc_te = IF(v_loi_sql = 1,
                       CONCAT('SQL_ERROR:', v_errno),
                       CONCAT(IFNULL(v_kq, 'NULL'), ':', IFNULL(v_ma, 'NULL')));

    -- SP2 chỉ đọc: dữ liệu phải giữ nguyên
    INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia, thong_bao)
    VALUES (p_ma_test, p_mo_ta, CONCAT('cif=', v_a, ', gia_tri=', v_b), p_ky_vong, v_thuc_te,
            IF(LOCATE(CONCAT('|', v_thuc_te, '|'), CONCAT('|', p_ky_vong, '|')) > 0
               AND v_l1 = v_l2 AND v_t1 = v_t2 AND v_k1 = v_k2 AND v_c1 = v_c2, 'OK', 'SAI'),
            IF(v_loi_sql = 1, v_msg, v_ld));
END $$

DROP PROCEDURE IF EXISTS t_dat_lenh $$
CREATE PROCEDURE t_dat_lenh(
    IN p_ma_test       VARCHAR(50),
    IN p_mo_ta         VARCHAR(255),
    IN p_cif_theo_doi  VARCHAR(50),    -- CIF (đã chuẩn hóa) để đo TGD trước/sau
    IN p_cif           TEXT,
    IN p_ma_lenh       TEXT,
    IN p_gia_tri       TEXT,
    IN p_ngay          TEXT,
    IN p_ky_vong       VARCHAR(200),
    IN p_kiem_tra_trx  TINYINT         -- 1 = kiểm tra không còn transaction mở
)
BEGIN
    DECLARE v_kq            VARCHAR(3)    DEFAULT NULL;
    DECLARE v_ma            VARCHAR(100)  DEFAULT NULL;
    DECLARE v_tb            VARCHAR(600)  DEFAULT NULL;
    DECLARE v_loi_sql       TINYINT       DEFAULT 0;
    DECLARE v_errno         INT           DEFAULT NULL;
    DECLARE v_msg           VARCHAR(600)  DEFAULT NULL;
    DECLARE v_tgd_truoc     DECIMAL(20,0) DEFAULT NULL;
    DECLARE v_tgd_sau       DECIMAL(20,0) DEFAULT NULL;
    DECLARE v_con_trx       INT           DEFAULT NULL;
    DECLARE v_thuc_te       VARCHAR(200)  DEFAULT NULL;
    DECLARE v_du_lieu_dung  TINYINT       DEFAULT 0;
    DECLARE v_a, v_b, v_c, v_d VARCHAR(200) DEFAULT NULL;
    DECLARE v_l1, v_k1, v_l2, v_k2 INT DEFAULT NULL;
    DECLARE v_t1, v_t2 DECIMAL(30,0) DEFAULT NULL;
    DECLARE v_c1, v_c2 VARCHAR(100) DEFAULT NULL;

    CALL t_hien_thi(p_cif, v_a);
    CALL t_hien_thi(p_ma_lenh, v_b);
    CALL t_hien_thi(p_gia_tri, v_c);
    CALL t_hien_thi(p_ngay, v_d);

    -- Dùng SET = (subquery) thay cho SELECT ... INTO: không có dòng thì ra NULL,
    -- không phát sinh NOT FOUND.
    SET v_tgd_truoc = (SELECT tgd FROM khach_hang WHERE cif = p_cif_theo_doi);
    CALL t_anh_chup(v_l1, v_t1, v_k1, v_c1);

    goi: BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
            GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
            SET v_loi_sql = 1;
        END;
        CALL sp_dat_lenh(p_cif, p_ma_lenh, p_gia_tri, p_ngay, v_kq, v_ma, v_tb);
    END goi;

    IF p_kiem_tra_trx = 1 THEN
        -- information_schema.innodb_trx được cache tối đa 0,1 giây;
        -- chờ 0,15 giây để chắc chắn đọc trạng thái mới.
        DO SLEEP(0.15);
        SET v_con_trx = (SELECT COUNT(*)
                           FROM information_schema.innodb_trx
                          WHERE trx_mysql_thread_id = CONNECTION_ID());
    END IF;

    SET v_tgd_sau = (SELECT tgd FROM khach_hang WHERE cif = p_cif_theo_doi);
    CALL t_anh_chup(v_l2, v_t2, v_k2, v_c2);

    SET v_thuc_te = IF(v_loi_sql = 1,
                       CONCAT('SQL_ERROR:', v_errno),
                       CONCAT(IFNULL(v_kq, 'NULL'), ':', IFNULL(v_ma, 'NULL')));

    IF v_thuc_te = 'YES:OK' THEN
        -- Đúng 1 lệnh mới; TGD của CIF theo dõi VÀ tổng TGD toàn bảng đều tăng
        -- đúng bằng giá trị (không cộng 2 lần, không cộng nhầm khách khác);
        -- danh mục HMGD và việc gán HMGD không đổi.
        SET v_du_lieu_dung = IFNULL(
                v_l2 = v_l1 + 1
            AND v_tgd_sau = v_tgd_truoc + CAST(p_gia_tri AS DECIMAL(20,0))
            AND v_t2 = v_t1 + CAST(p_gia_tri AS DECIMAL(20,0))
            AND v_k2 = v_k1 AND v_c2 = v_c1, 0);
    ELSE
        -- Không có gì thay đổi (không ghi dở dang)
        SET v_du_lieu_dung = IFNULL(
                v_l2 = v_l1
            AND v_tgd_sau <=> v_tgd_truoc
            AND v_t2 = v_t1 AND v_k2 = v_k1 AND v_c2 = v_c1, 0);
    END IF;

    INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia, thong_bao,
                              so_lenh_moi, tgd_truoc, tgd_sau, con_trx)
    VALUES (p_ma_test, p_mo_ta,
            CONCAT('cif=', v_a, ', ma_lenh=', v_b, ', gia_tri=', v_c, ', ngay=', v_d),
            p_ky_vong, v_thuc_te,
            IF(LOCATE(CONCAT('|', v_thuc_te, '|'), CONCAT('|', p_ky_vong, '|')) > 0
               AND v_du_lieu_dung = 1
               AND (p_kiem_tra_trx = 0 OR v_con_trx = 0), 'OK', 'SAI'),
            IF(v_loi_sql = 1, v_msg, v_tb),
            v_l2 - v_l1, v_tgd_truoc, v_tgd_sau, v_con_trx);
END $$

-- Chạy trực tiếp một câu SQL ghi dữ liệu (INSERT/UPDATE/DELETE) để kiểm tra
-- ràng buộc schema. Kỳ vọng: bị từ chối bằng đúng mã lỗi, và dữ liệu không đổi.
DROP PROCEDURE IF EXISTS t_sql_loi $$
CREATE PROCEDURE t_sql_loi(
    IN p_ma_test  VARCHAR(50),
    IN p_mo_ta    VARCHAR(255),
    IN p_cau_lenh TEXT,
    IN p_ky_vong  VARCHAR(200)
)
BEGIN
    DECLARE v_loi_sql  TINYINT      DEFAULT 0;
    DECLARE v_errno    INT          DEFAULT NULL;
    DECLARE v_msg      VARCHAR(600) DEFAULT NULL;
    DECLARE v_thuc_te  VARCHAR(200) DEFAULT NULL;
    DECLARE v_l1, v_k1, v_l2, v_k2 INT DEFAULT NULL;
    DECLARE v_t1, v_t2 DECIMAL(30,0) DEFAULT NULL;
    DECLARE v_c1, v_c2 VARCHAR(100) DEFAULT NULL;

    CALL t_anh_chup(v_l1, v_t1, v_k1, v_c1);
    SET @t_sql = p_cau_lenh;

    goi: BEGIN
        DECLARE EXIT HANDLER FOR SQLEXCEPTION
        BEGIN
            GET DIAGNOSTICS CONDITION 1 v_errno = MYSQL_ERRNO, v_msg = MESSAGE_TEXT;
            SET v_loi_sql = 1;
        END;
        PREPARE t_stmt FROM @t_sql;
        EXECUTE t_stmt;
    END goi;

    don_dep: BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;  -- chưa PREPARE được thì bỏ qua
        DEALLOCATE PREPARE t_stmt;
    END don_dep;

    CALL t_anh_chup(v_l2, v_t2, v_k2, v_c2);

    SET v_thuc_te = IF(v_loi_sql = 1, CONCAT('SQL_ERROR:', v_errno), 'KHONG_LOI');

    INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia, thong_bao)
    VALUES (p_ma_test, p_mo_ta, LEFT(p_cau_lenh, 300), p_ky_vong, v_thuc_te,
            IF(LOCATE(CONCAT('|', v_thuc_te, '|'), CONCAT('|', p_ky_vong, '|')) > 0
               AND v_l1 = v_l2 AND v_t1 = v_t2 AND v_k1 = v_k2 AND v_c1 = v_c2, 'OK', 'SAI'),
            v_msg);
END $$

DELIMITER ;


-- =====================================================
-- A. SP1 sp_check_thoi_han   (CIF001: HMGD 1, hết hạn 2026-12-31)
-- =====================================================
CALL t_check_thoi_han('A01', 'Trong hạn',                         'CIF001', '2026-12-14 09:30:15.123', 'PASS:OK');
CALL t_check_thoi_han('A02', 'Mili giây cuối của ngày hết hạn',   'CIF001', '2026-12-31 23:59:59.999', 'PASS:OK');
CALL t_check_thoi_han('A03', 'Quá hạn 1 ngày',                    'CIF001', '2027-01-01 00:00:00.000', 'FAIL:QUA_THOI_HAN');
-- 4 chữ số lẻ: MySQL LÀM TRÒN về 3 chữ số => 2027-01-01 00:00:00.000
CALL t_check_thoi_han('A04', 'Phần lẻ .9995 bị làm tròn sang ngày sau', 'CIF001', '2026-12-31 23:59:59.9995', 'FAIL:QUA_THOI_HAN');
CALL t_check_thoi_han('A05', 'CIF chữ thường được chuẩn hóa',     'cif001', '2026-12-14 09:30:15.123', 'PASS:OK');
CALL t_check_thoi_han('A06', 'CIF không tồn tại',                 'CIF999', '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_TON_TAI');
CALL t_check_thoi_han('A07', 'Khách chưa gán HMGD',               'CIF003', '2026-12-14 09:30:15.123', 'FAIL:CHUA_GAN_HMGD');
CALL t_check_thoi_han('A08', 'HMGD không tồn tại',                'CIF007', '2026-12-14 09:30:15.123', 'FAIL:HMGD_KHONG_TON_TAI');
CALL t_check_thoi_han('A09', 'CIF NULL',                          NULL,     '2026-12-14 09:30:15.123', 'FAIL:CIF_TRONG');
CALL t_check_thoi_han('A10', 'CIF rỗng',                          '',       '2026-12-14 09:30:15.123', 'FAIL:CIF_TRONG');
CALL t_check_thoi_han('A11', 'CIF chỉ có dấu cách',               '   ',    '2026-12-14 09:30:15.123', 'FAIL:CIF_TRONG');
CALL t_check_thoi_han('A12', 'CIF chỉ có tab + LF',
     CONCAT(CHAR(9 USING utf8mb4), CHAR(10 USING utf8mb4)),        '2026-12-14 09:30:15.123', 'FAIL:CIF_TRONG');
CALL t_check_thoi_han('A13', 'CIF có tab ở cuối',
     CONCAT('CIF001', CHAR(9 USING utf8mb4)),                      '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_thoi_han('A14', 'CIF có dấu cách ở đầu',             ' CIF001', '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_thoi_han('A15', 'CIF có CR LF ở cuối',
     CONCAT('CIF001', CHAR(13 USING utf8mb4), CHAR(10 USING utf8mb4)), '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_thoi_han('A16', 'CIF có khoảng trắng NBSP (U+00A0)',
     CONCAT('CIF001', CONVERT(X'C2A0' USING utf8mb4)),             '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_thoi_han('A17', 'CIF có dấu cách ở giữa',            'CIF 001', '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_thoi_han('A18', 'CIF 51 ký tự',                      REPEAT('A', 51),  '2026-12-14 09:30:15.123', 'FAIL:CIF_QUA_DAI');
-- Quá 255 ký tự: lỗi khi gán tham số, TRƯỚC khi procedure chạy
CALL t_check_thoi_han('A19', 'CIF 256 ký tự (lỗi chuyển đổi tham số)', REPEAT('A', 256), '2026-12-14 09:30:15.123', 'SQL_ERROR:1406');
CALL t_check_thoi_han('A20', 'Ngày NULL',                         'CIF001', NULL,                   'FAIL:NGAY_TRONG');
CALL t_check_thoi_han('A21', 'Ngày 30/02 không tồn tại',          'CIF001', '2026-02-30 10:00:00',  'SQL_ERROR:1292');
CALL t_check_thoi_han('A22', 'Tháng 13',                          'CIF001', '2026-13-01 10:00:00',  'SQL_ERROR:1292');
CALL t_check_thoi_han('A23', 'Ngày không phải định dạng ngày',    'CIF001', 'abc',                  'SQL_ERROR:1292');
CALL t_check_thoi_han('A24', 'Định dạng dd/mm/yyyy',              'CIF001', '14/12/2026 09:30:15',  'SQL_ERROR:1292');
CALL t_check_thoi_han('A25', 'Năm 10000 (ngoài miền DATETIME)',   'CIF001', '10000-01-01 00:00:00', 'SQL_ERROR:1292');
CALL t_check_thoi_han('A26', 'CIF chỉ có NBSP',                  CONVERT(X'C2A0' USING utf8mb4),  '2026-12-14 09:30:15.123', 'FAIL:CIF_TRONG');
CALL t_check_thoi_han('A27', 'CIF chỉ có VT (tab dọc)',          CHAR(11 USING utf8mb4),    '2026-12-14 09:30:15.123', 'FAIL:CIF_TRONG');
-- Với regex cũ '^...+$', LF cuối chuỗi có thể lọt qua kiểm tra định dạng
CALL t_check_thoi_han('A28', 'CIF hợp lệ + LF ở cuối',
     CONCAT('CIF001', CHAR(10 USING utf8mb4)),                                       '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_thoi_han('A29', 'CIF có ký tự ngoài ASCII',          'CIFĐ01', '2026-12-14 09:30:15.123', 'FAIL:CIF_KHONG_HOP_LE');


-- =====================================================
-- B. SP2 sp_check_han_muc   (CIF001: TGD 80.000.000, hạn mức 100.000.000)
-- =====================================================
CALL t_check_han_muc('B01', 'Đúng bằng hạn mức',                  'CIF001', '20000000', 'PASS:OK');
CALL t_check_han_muc('B02', 'Vượt hạn mức đúng 1 đồng',           'CIF001', '20000001', 'FAIL:VUOT_HAN_MUC');
CALL t_check_han_muc('B03', 'Giá trị bằng 0',                     'CIF001', '0',        'FAIL:GIA_TRI_KHONG_DUONG');
CALL t_check_han_muc('B04', 'Giá trị âm',                         'CIF001', '-1000',    'FAIL:GIA_TRI_KHONG_DUONG');
CALL t_check_han_muc('B05', 'Giá trị NULL',                       'CIF001', NULL,       'FAIL:GIA_TRI_TRONG');
CALL t_check_han_muc('B06', 'Giá trị 1000.5 (có phần lẻ)',        'CIF001', '1000.5',   'FAIL:GIA_TRI_CO_PHAN_LE');
CALL t_check_han_muc('B07', 'Giá trị 1000.0 (phần lẻ bằng 0)',    'CIF001', '1000.0',   'PASS:OK');
-- Nếu tham số là DECIMAL(20,0), 0.4 sẽ bị làm tròn thành 0 trước khi kiểm tra
CALL t_check_han_muc('B08', 'Giá trị 0.4 không bị làm tròn mất',  'CIF001', '0.4',      'FAIL:GIA_TRI_CO_PHAN_LE');
CALL t_check_han_muc('B09', 'Giá trị 10^20 (vượt DECIMAL(20,0))', 'CIF001', '100000000000000000000', 'FAIL:GIA_TRI_VUOT_MIEN');
-- Giá trị lớn nhất hợp lệ: TGD + giá trị không bị tràn số, chỉ vượt hạn mức
CALL t_check_han_muc('B10', 'Giá trị lớn nhất DECIMAL(20,0)',     'CIF001', '99999999999999999999',  'FAIL:VUOT_HAN_MUC');
CALL t_check_han_muc('B11', 'Giá trị không phải số',              'CIF001', 'abc',      'SQL_ERROR:1366|SQL_ERROR:1265');
CALL t_check_han_muc('B12', 'Giá trị 1e40 (vượt DECIMAL(65,30))', 'CIF001', '1e40',     'SQL_ERROR:1264|SQL_ERROR:1366');
CALL t_check_han_muc('B13', 'CIF không tồn tại',                  'CIF999', '1000',     'FAIL:CIF_KHONG_TON_TAI');
CALL t_check_han_muc('B14', 'Khách chưa gán HMGD',                'CIF003', '1000',     'FAIL:CHUA_GAN_HMGD');
CALL t_check_han_muc('B15', 'HMGD không tồn tại',                 'CIF007', '1000',     'FAIL:HMGD_KHONG_TON_TAI');
CALL t_check_han_muc('B16', 'CIF NULL',                           NULL,     '1000',     'FAIL:CIF_TRONG');
CALL t_check_han_muc('B17', 'CIF chỉ có tab',                     CHAR(9 USING utf8mb4), '1000', 'FAIL:CIF_TRONG');
CALL t_check_han_muc('B18', 'CIF hợp lệ + LF ở cuối',             CONCAT('CIF001', CHAR(10 USING utf8mb4)), '1000', 'FAIL:CIF_KHONG_HOP_LE');
CALL t_check_han_muc('B19', 'CIF rỗng',                           '',       '1000',     'FAIL:CIF_TRONG');


-- =====================================================
-- C. SP3 sp_dat_lenh
-- Chạy đúng thứ tự vì TGD thay đổi sau mỗi lệnh YES.
-- Tham số: ma_test, mô tả, CIF theo dõi, CIF, mã lệnh, giá trị, ngày,
--          kỳ vọng, có kiểm tra transaction mở hay không
-- =====================================================

-- ---------- Nghiệp vụ chính ----------
CALL t_dat_lenh('C01', 'Tạo lệnh, TGD 80tr -> 90tr', 'CIF001',
     'CIF001', 'L001', '10000000', '2026-12-14 09:30:15.123', 'YES:OK', 1);
CALL t_dat_lenh('C02', 'Biên ngày hết hạn + đúng bằng hạn mức, TGD -> 100tr', 'CIF001',
     'CIF001', 'L002', '10000000', '2026-12-31 23:59:59.999', 'YES:OK', 1);
CALL t_dat_lenh('C03', 'Vượt hạn mức đúng 1 đồng', 'CIF001',
     'CIF001', 'L003', '1', '2026-12-14 10:00:00.000', 'NO:VUOT_HAN_MUC', 1);
CALL t_dat_lenh('C04', 'Quá hạn, hạn mức vẫn đủ', 'CIF002',
     'CIF002', 'L004', '50000000', '2027-01-01 08:00:00.000', 'NO:QUA_THOI_HAN', 1);
CALL t_dat_lenh('C05', 'Cả hai điều kiện FAIL', 'CIF002',
     'CIF002', 'L005', '200000000', '2027-01-01 08:00:00.000', 'NO:QUA_THOI_HAN,VUOT_HAN_MUC', 1);
CALL t_dat_lenh('C06', 'Khách mới TGD mặc định 0 -> 50tr', 'CIF002',
     'CIF002', 'L006', '50000000', '2026-12-14 14:45:30.500', 'YES:OK', 1);
CALL t_dat_lenh('C07', 'CIF và mã lệnh chữ thường được chuẩn hóa (lưu L007)', 'CIF002',
     'cif002', 'l007', '1000', '2026-12-14 15:00:00.000', 'YES:OK', 1);

-- ---------- Khách hàng / HMGD ----------
CALL t_dat_lenh('C08', 'Khách chưa gán HMGD', 'CIF003',
     'CIF003', 'L008', '1000', '2026-12-14 15:00:00.000', 'NO:CHUA_GAN_HMGD', 1);
CALL t_dat_lenh('C09', 'HMGD không tồn tại', 'CIF007',
     'CIF007', 'L009', '1000', '2026-12-14 15:00:00.000', 'NO:HMGD_KHONG_TON_TAI', 1);
CALL t_dat_lenh('C10', 'CIF không tồn tại', 'CIF999',
     'CIF999', 'L010', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_KHONG_TON_TAI', 1);

-- ---------- Giá trị giao dịch ----------
CALL t_dat_lenh('C11', 'Giá trị bằng 0', 'CIF002',
     'CIF002', 'L011', '0', '2026-12-14 15:00:00.000', 'NO:GIA_TRI_KHONG_DUONG', 1);
CALL t_dat_lenh('C12', 'Giá trị âm', 'CIF002',
     'CIF002', 'L012', '-1000', '2026-12-14 15:00:00.000', 'NO:GIA_TRI_KHONG_DUONG', 1);
CALL t_dat_lenh('C13', 'Giá trị NULL', 'CIF002',
     'CIF002', 'L013', NULL, '2026-12-14 15:00:00.000', 'NO:GIA_TRI_TRONG', 1);
CALL t_dat_lenh('C14', 'Giá trị 1000.5', 'CIF002',
     'CIF002', 'L014', '1000.5', '2026-12-14 15:00:00.000', 'NO:GIA_TRI_CO_PHAN_LE', 1);
CALL t_dat_lenh('C15', 'Giá trị 10^20 (vượt miền)', 'CIF002',
     'CIF002', 'L015', '100000000000000000000', '2026-12-14 15:00:00.000', 'NO:GIA_TRI_VUOT_MIEN', 1);
CALL t_dat_lenh('C16', 'Giá trị không phải số (lỗi chuyển đổi tham số)', 'CIF002',
     'CIF002', 'L016', 'abc', '2026-12-14 15:00:00.000', 'SQL_ERROR:1366|SQL_ERROR:1265', 1);

-- ---------- CIF ----------
CALL t_dat_lenh('C17', 'CIF NULL', 'CIF002',
     NULL, 'L017', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_TRONG', 1);
CALL t_dat_lenh('C18', 'CIF rỗng', 'CIF002',
     '', 'L018', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_TRONG', 1);
CALL t_dat_lenh('C19', 'CIF chỉ có dấu cách + tab', 'CIF002',
     CONCAT(' ', CHAR(9 USING utf8mb4)), 'L019', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_TRONG', 1);
CALL t_dat_lenh('C20', 'CIF có dấu cách ở giữa', 'CIF002',
     'CIF 002', 'L020', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C21', 'CIF có LF ở cuối', 'CIF002',
     CONCAT('CIF002', CHAR(10 USING utf8mb4)), 'L021', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C22', 'CIF 51 ký tự', 'CIF002',
     REPEAT('A', 51), 'L022', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_QUA_DAI', 1);

-- ---------- Mã lệnh ----------
CALL t_dat_lenh('C23', 'Mã lệnh NULL', 'CIF002',
     'CIF002', NULL, '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_TRONG', 1);
CALL t_dat_lenh('C24', 'Mã lệnh rỗng', 'CIF002',
     'CIF002', '', '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_TRONG', 1);
CALL t_dat_lenh('C25', 'Mã lệnh chỉ có dấu cách', 'CIF002',
     'CIF002', '   ', '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_TRONG', 1);
CALL t_dat_lenh('C26', 'Mã lệnh có dấu cách ở giữa', 'CIF002',
     'CIF002', 'L 026', '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C27', 'Mã lệnh 51 ký tự', 'CIF002',
     'CIF002', REPEAT('L', 51), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_QUA_DAI', 1);
CALL t_dat_lenh('C28', 'Mã lệnh 256 ký tự (lỗi chuyển đổi tham số)', 'CIF002',
     'CIF002', REPEAT('L', 256), '1000', '2026-12-14 15:00:00.000', 'SQL_ERROR:1406', 1);

-- ---------- Ngày đặt lệnh ----------
CALL t_dat_lenh('C29', 'Ngày NULL', 'CIF002',
     'CIF002', 'L029', '1000', NULL, 'NO:NGAY_TRONG', 1);
CALL t_dat_lenh('C30', 'Ngày 30/02 (lỗi chuyển đổi tham số)', 'CIF002',
     'CIF002', 'L030', '1000', '2026-02-30 10:00:00', 'SQL_ERROR:1292', 1);
CALL t_dat_lenh('C31', 'Ngày sai định dạng (lỗi chuyển đổi tham số)', 'CIF002',
     'CIF002', 'L031', '1000', 'abc', 'SQL_ERROR:1292', 1);

-- ---------- Idempotency: request gửi lại sau khi đã COMMIT ----------
CALL t_dat_lenh('C32', 'Gửi lại đúng request C06: không tạo thêm, không cộng TGD', 'CIF002',
     'CIF002', 'L006', '50000000', '2026-12-14 14:45:30.500', 'YES:DA_GHI_NHAN', 1);
-- CIF001 đã chạm hạn mức; nếu đánh giá lại sẽ ra VUOT_HAN_MUC.
-- Idempotency phải trả về kết quả đã ghi nhận, không phải NO.
CALL t_dat_lenh('C33', 'Gửi lại C01 khi TGD đã chạm hạn mức', 'CIF001',
     'CIF001', 'L001', '10000000', '2026-12-14 09:30:15.123', 'YES:DA_GHI_NHAN', 1);
CALL t_dat_lenh('C34', 'Gửi lại C01 bằng chữ thường', 'CIF001',
     'cif001', 'l001', '10000000', '2026-12-14 09:30:15.123', 'YES:DA_GHI_NHAN', 1);
CALL t_dat_lenh('C35', 'Cùng mã lệnh, khác CIF', 'CIF002',
     'CIF002', 'L001', '1000', '2026-12-14 15:00:00.000', 'NO:XUNG_DOT_MA_LENH', 1);
CALL t_dat_lenh('C36', 'Cùng mã lệnh, khác số tiền', 'CIF001',
     'CIF001', 'L001', '5000000', '2026-12-14 09:30:15.123', 'NO:XUNG_DOT_MA_LENH', 1);
CALL t_dat_lenh('C37', 'Cùng mã lệnh, khác thời điểm 1 mili giây', 'CIF001',
     'CIF001', 'L001', '10000000', '2026-12-14 09:30:15.124', 'NO:XUNG_DOT_MA_LENH', 1);

-- ---------- Hợp đồng transaction ----------
-- Gọi khi autocommit = 0 (giống Spring @Transactional): phải bị từ chối bằng
-- lỗi SQL 1644, và procedure KHÔNG được commit/rollback transaction bên gọi.
-- Không kiểm tra con_trx vì bên gọi cố ý đang có transaction.
SET autocommit = 0;
CALL t_dat_lenh('C38', 'Gọi khi autocommit = 0: từ chối, không đụng transaction bên gọi', 'CIF002',
     'CIF002', 'L038', '1000', '2026-12-14 15:00:00.000', 'SQL_ERROR:1644', 0);
COMMIT;
SET autocommit = 1;

-- ---------- Khoảng trắng và định dạng (bổ sung) ----------
-- Phân biệt: NULL / rỗng / chỉ khoảng trắng  => *_TRONG
--            có ký tự bị cấm (kể cả khoảng trắng lẫn trong mã) => *_KHONG_HOP_LE
CALL t_dat_lenh('C39', 'Mã lệnh chỉ có tab', 'CIF002',
     'CIF002', CHAR(9 USING utf8mb4), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_TRONG', 1);
CALL t_dat_lenh('C40', 'Mã lệnh chỉ có CR LF', 'CIF002',
     'CIF002', CONCAT(CHAR(13 USING utf8mb4), CHAR(10 USING utf8mb4)), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_TRONG', 1);
CALL t_dat_lenh('C41', 'Mã lệnh chỉ có NBSP', 'CIF002',
     'CIF002', CONVERT(X'C2A0' USING utf8mb4), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_TRONG', 1);
CALL t_dat_lenh('C42', 'Mã lệnh có tab ở cuối', 'CIF002',
     'CIF002', CONCAT('L042', CHAR(9 USING utf8mb4)), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C43', 'Mã lệnh có dấu cách ở đầu', 'CIF002',
     'CIF002', ' L043', '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_KHONG_HOP_LE', 1);
-- Quan trọng: nếu lọt qua, mã lệnh chứa ký tự xuống dòng sẽ bị LƯU vào DB
CALL t_dat_lenh('C44', 'Mã lệnh hợp lệ + LF ở cuối (không được lưu)', 'CIF002',
     'CIF002', CONCAT('L044', CHAR(10 USING utf8mb4)), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C45', 'Mã lệnh hợp lệ + CR LF ở cuối', 'CIF002',
     'CIF002', CONCAT('L045', CHAR(13 USING utf8mb4), CHAR(10 USING utf8mb4)), '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C46', 'CIF chỉ có CR', 'CIF002',
     CHAR(13 USING utf8mb4), 'L046', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_TRONG', 1);
CALL t_dat_lenh('C47', 'CIF chỉ có VT (tab dọc)', 'CIF002',
     CHAR(11 USING utf8mb4), 'L047', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_TRONG', 1);
CALL t_dat_lenh('C48', 'CIF hợp lệ + LF ở cuối', 'CIF002',
     CONCAT('CIF002', CHAR(10 USING utf8mb4)), 'L048', '1000', '2026-12-14 15:00:00.000', 'NO:CIF_KHONG_HOP_LE', 1);
CALL t_dat_lenh('C49', 'Mã lệnh có ký tự ngoài ASCII', 'CIF002',
     'CIF002', 'LỆNH49', '1000', '2026-12-14 15:00:00.000', 'NO:MA_LENH_KHONG_HOP_LE', 1);


-- =====================================================
-- E. GIẢ LẬP LỖI SQL GIỮA TRANSACTION   (CIF006: TGD 0, HMGD 2)
-- Cả 3 lỗi phải: ném lỗi SQL ra ngoài (không đổi thành NO),
-- ROLLBACK toàn bộ, không còn transaction/khóa.
-- E04 dùng lại đúng mã lệnh E-001 => chứng minh E01..E03 không để lại gì.
-- =====================================================
SET @hmgd_test_loi = 'INSERT_LENH';
CALL t_dat_lenh('E01', 'Lỗi khi INSERT lệnh', 'CIF006',
     'CIF006', 'E-001', '1000000', '2026-12-14 16:00:00.000', 'SQL_ERROR:1644', 1);

SET @hmgd_test_loi = 'TRUOC_UPDATE_TGD';
CALL t_dat_lenh('E02', 'Lỗi sau INSERT, trước UPDATE TGD: INSERT phải bị hoàn tác', 'CIF006',
     'CIF006', 'E-001', '1000000', '2026-12-14 16:00:00.000', 'SQL_ERROR:1644', 1);

SET @hmgd_test_loi = 'SAU_UPDATE_TGD';
CALL t_dat_lenh('E03', 'Lỗi sau UPDATE TGD, trước COMMIT: cả INSERT và UPDATE bị hoàn tác', 'CIF006',
     'CIF006', 'E-001', '1000000', '2026-12-14 16:00:00.000', 'SQL_ERROR:1644', 1);

SET @hmgd_test_loi = NULL;
CALL t_dat_lenh('E04', 'Sau các lỗi: đặt lại đúng mã E-001 phải thành công', 'CIF006',
     'CIF006', 'E-001', '1000000', '2026-12-14 16:00:00.000', 'YES:OK', 1);


-- =====================================================
-- S. RÀNG BUỘC SCHEMA (ghi trực tiếp vào bảng, bỏ qua procedure)
-- Mỗi câu phải bị database từ chối đúng mã lỗi, và dữ liệu không đổi.
--   1048 = NOT NULL, 1062 = trùng UNIQUE, 1451/1452 = khóa ngoại,
--   3819 = vi phạm CHECK
-- =====================================================
CALL t_sql_loi('S01', 'TGD NULL bị chặn',
     'INSERT INTO khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id) VALUES (''KH010'', ''CIF010'', NULL, 1)',
     'SQL_ERROR:1048');
CALL t_sql_loi('S02', 'TGD âm bị chặn',
     'INSERT INTO khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id) VALUES (''KH010'', ''CIF010'', -1, 1)',
     'SQL_ERROR:3819');
CALL t_sql_loi('S03', 'CIF chữ thường bị chặn',
     'INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES (''KH010'', ''cif010'', 1)',
     'SQL_ERROR:3819');
CALL t_sql_loi('S04', 'CIF trùng bị chặn',
     'INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES (''KH010'', ''CIF001'', 1)',
     'SQL_ERROR:1062');
CALL t_sql_loi('S05', 'CIF có dấu cách cuối bị chặn',
     'INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES (''KH010'', ''CIF001 '', 1)',
     'SQL_ERROR:3819');
CALL t_sql_loi('S06', 'CIF có LF cuối bị chặn',
     CONCAT('INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES (''KH010'', ''CIF010', CHAR(10 USING utf8mb4), ''', 1)'),
     'SQL_ERROR:3819');
CALL t_sql_loi('S07', 'Khách trỏ tới HMGD không tồn tại bị chặn',
     'INSERT INTO khach_hang (ma_khach_hang, cif, danh_muc_hmgd_id) VALUES (''KH010'', ''CIF010'', 999)',
     'SQL_ERROR:1452');
CALL t_sql_loi('S08', 'Lệnh giá trị 0 bị chặn',
     'INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''S08'', ''CIF001'', 0, ''2026-12-14 00:00:00'')',
     'SQL_ERROR:3819');
CALL t_sql_loi('S09', 'Lệnh giá trị âm bị chặn',
     'INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''S09'', ''CIF001'', -5, ''2026-12-14 00:00:00'')',
     'SQL_ERROR:3819');
CALL t_sql_loi('S10', 'Lệnh của CIF không tồn tại bị chặn',
     'INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''S10'', ''CIF999'', 1000, ''2026-12-14 00:00:00'')',
     'SQL_ERROR:1452');
CALL t_sql_loi('S11', 'Mã lệnh trùng bị chặn',
     'INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''L001'', ''CIF001'', 1000, ''2026-12-14 00:00:00'')',
     'SQL_ERROR:1062');
CALL t_sql_loi('S12', 'Mã lệnh chữ thường bị chặn',
     'INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''s12'', ''CIF001'', 1000, ''2026-12-14 00:00:00'')',
     'SQL_ERROR:3819');
CALL t_sql_loi('S13', 'Mã lệnh có LF cuối bị chặn',
     CONCAT('INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''S13', CHAR(10 USING utf8mb4), ''', ''CIF001'', 1000, ''2026-12-14 00:00:00'')'),
     'SQL_ERROR:3819');
CALL t_sql_loi('S14', 'Ngày đặt lệnh NULL bị chặn',
     'INSERT INTO lenh (ma_lenh, cif, gia_tri_giao_dich, ngay_dat_lenh) VALUES (''S14'', ''CIF001'', 1000, NULL)',
     'SQL_ERROR:1048');
CALL t_sql_loi('S15', 'Hạn mức âm bị chặn',
     'INSERT INTO danh_muc_hmgd (gia_tri, thoi_han) VALUES (-1, ''2099-12-31'')',
     'SQL_ERROR:3819');
CALL t_sql_loi('S16', 'Thời hạn NULL bị chặn',
     'INSERT INTO danh_muc_hmgd (gia_tri, thoi_han) VALUES (1000, NULL)',
     'SQL_ERROR:1048');
CALL t_sql_loi('S17', 'Xóa khách đã có lệnh bị chặn',
     'DELETE FROM khach_hang WHERE cif = ''CIF001''',
     'SQL_ERROR:1451');
CALL t_sql_loi('S18', 'Cập nhật TGD thành số âm bị chặn',
     'UPDATE khach_hang SET tgd = -1 WHERE cif = ''CIF002''',
     'SQL_ERROR:3819');
CALL t_sql_loi('S19', 'Xóa HMGD đang được gán bị chặn',
     'DELETE FROM danh_muc_hmgd WHERE id = 1',
     'SQL_ERROR:1451');


-- =====================================================
-- R. KIỂM TRA PROCEDURE ĐÃ CÀI VÀ CÁCH REGEX CHẠY TRÊN SERVER NÀY
-- R01-R03: định nghĩa procedure đang cài trên server phải đúng phiên bản
--   này (tránh trường hợp chạy file cũ hoặc bản copy bị nhân đôi '\').
-- R04-R13: hành vi thật của regex trên server.
-- =====================================================

-- R00: đủ 3 procedure đã được cài
INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia)
SELECT 'R00', 'Đủ 3 procedure nghiệp vụ đã được cài', 'information_schema.ROUTINES',
       '3', CAST(COUNT(*) AS CHAR), IF(COUNT(*) = 3, 'OK', 'SAI')
  FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA = 'hmgd_db'
   AND ROUTINE_TYPE = 'PROCEDURE'
   AND ROUTINE_NAME IN ('sp_check_thoi_han', 'sp_check_han_muc', 'sp_dat_lenh');

-- R01: số lần dùng kiểm tra khoảng trắng: SP1 = 1, SP2 = 1, SP3 = 2 (CIF, mã lệnh)
INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia)
SELECT CONCAT('R01-', x.ten), 'Procedure đã cài dùng đúng kiểm tra khoảng trắng', 'information_schema.ROUTINES',
       CAST(x.ky_vong AS CHAR), CAST(x.thuc_te AS CHAR),
       IF(x.thuc_te = x.ky_vong, 'OK', 'SAI')
  FROM (SELECT r.ROUTINE_NAME AS ten,
               CASE r.ROUTINE_NAME WHEN 'sp_dat_lenh' THEN 2 ELSE 1 END AS ky_vong,
               (CHAR_LENGTH(r.ROUTINE_DEFINITION)
                - CHAR_LENGTH(REPLACE(r.ROUTINE_DEFINITION, '[^[:space:]]', '')))
               DIV CHAR_LENGTH('[^[:space:]]') AS thuc_te
          FROM information_schema.ROUTINES r
         WHERE r.ROUTINE_SCHEMA = 'hmgd_db'
           AND r.ROUTINE_NAME IN ('sp_check_thoi_han', 'sp_check_han_muc', 'sp_dat_lenh')) x;

-- R02: số lần dùng kiểm tra định dạng: SP1 = 1, SP2 = 1, SP3 = 2
INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia)
SELECT CONCAT('R02-', x.ten), 'Procedure đã cài dùng đúng kiểm tra định dạng', 'information_schema.ROUTINES',
       CAST(x.ky_vong AS CHAR), CAST(x.thuc_te AS CHAR),
       IF(x.thuc_te = x.ky_vong, 'OK', 'SAI')
  FROM (SELECT r.ROUTINE_NAME AS ten,
               CASE r.ROUTINE_NAME WHEN 'sp_dat_lenh' THEN 2 ELSE 1 END AS ky_vong,
               (CHAR_LENGTH(r.ROUTINE_DEFINITION)
                - CHAR_LENGTH(REPLACE(r.ROUTINE_DEFINITION, '[^A-Za-z0-9_-]', '')))
               DIV CHAR_LENGTH('[^A-Za-z0-9_-]') AS thuc_te
          FROM information_schema.ROUTINES r
         WHERE r.ROUTINE_SCHEMA = 'hmgd_db'
           AND r.ROUTINE_NAME IN ('sp_check_thoi_han', 'sp_check_han_muc', 'sp_dat_lenh')) x;

-- R03: định nghĩa procedure không còn ký tự gạch ngược (mã ASCII 92)
INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia)
SELECT CONCAT('R03-', r.ROUTINE_NAME),
       'Procedure đã cài không chứa dấu gạch ngược',
       'information_schema.ROUTINES',
       '0',
       CAST(LOCATE(CHAR(92), r.ROUTINE_DEFINITION) AS CHAR),
       IF(LOCATE(CHAR(92), r.ROUTINE_DEFINITION) = 0, 'OK', 'SAI')
  FROM information_schema.ROUTINES r
 WHERE r.ROUTINE_SCHEMA = 'hmgd_db'
   AND r.ROUTINE_NAME IN ('sp_check_thoi_han', 'sp_check_han_muc', 'sp_dat_lenh');

-- R04-R13: hành vi regex. Cột thuc_te: 1 = đúng, 0 = sai.
INSERT INTO test_ket_qua (ma_test, mo_ta, dau_vao, ky_vong, thuc_te, danh_gia)
SELECT t.ma, t.mo_ta, t.dau_vao, t.ky_vong, CAST(t.thuc_te AS CHAR),
       IF(LOCATE(CONCAT('|', t.thuc_te, '|'), CONCAT('|', t.ky_vong, '|')) > 0, 'OK', 'SAI')
  FROM (
    SELECT 'R04' AS ma, 'Trống: chuỗi rỗng' AS mo_ta, '''''' AS dau_vao, '1' AS ky_vong,
           NOT REGEXP_LIKE('', '[^[:space:]]') AS thuc_te
    UNION ALL SELECT 'R05', 'Trống: 3 dấu cách', '''   ''', '1',
           NOT REGEXP_LIKE('   ', '[^[:space:]]')
    UNION ALL SELECT 'R06', 'Trống: tab + CR + LF', '<TAB><CR><LF>', '1',
           NOT REGEXP_LIKE(CONCAT(CHAR(9 USING utf8mb4), CHAR(13 USING utf8mb4), CHAR(10 USING utf8mb4)), '[^[:space:]]')
    UNION ALL SELECT 'R07', 'Trống: VT', '<VT>', '1',
           NOT REGEXP_LIKE(CHAR(11 USING utf8mb4), '[^[:space:]]')
    UNION ALL SELECT 'R08', 'Trống: NBSP', '<NBSP>', '1',
           NOT REGEXP_LIKE(CONVERT(X'C2A0' USING utf8mb4), '[^[:space:]]')
    UNION ALL SELECT 'R09', 'Không trống: '' A ''', ''' A ''', '0',
           NOT REGEXP_LIKE(' A ', '[^[:space:]]')
    UNION ALL SELECT 'R10', 'Định dạng hợp lệ: CIF-0_1', '''CIF-0_1''', '0',
           REGEXP_LIKE('CIF-0_1', '[^A-Za-z0-9_-]', 'c')
    UNION ALL SELECT 'R11', 'Sai định dạng: LF ở cuối', '''CIF001<LF>''', '1',
           REGEXP_LIKE(CONCAT('CIF001', CHAR(10 USING utf8mb4)), '[^A-Za-z0-9_-]', 'c')
    UNION ALL SELECT 'R12', 'Sai định dạng: dấu cách ở giữa', '''CIF 001''', '1',
           REGEXP_LIKE('CIF 001', '[^A-Za-z0-9_-]', 'c')
    -- THÔNG TIN (không ảnh hưởng code mới): regex CŨ có neo '$' có chấp nhận
    -- LF ở cuối không. 1 = có (đúng lỗ hổng đã sửa), 0 = server này không bị.
    UNION ALL SELECT 'R13', 'THÔNG TIN: regex cũ ^...+$ có nhận LF cuối không', '''CIF001<LF>''', '0|1',
           REGEXP_LIKE(CONCAT('CIF001', CHAR(10 USING utf8mb4)), '^[A-Za-z0-9_-]+$', 'c')
  ) t;


-- =====================================================
-- Z. KIỂM TRA TOÀN CỤC SAU KHI CHẠY
-- =====================================================

-- Z01: chỉ đúng các lệnh YES:OK được tạo (lưu dạng chữ hoa)
INSERT INTO test_ket_qua (ma_test, mo_ta, ky_vong, thuc_te, danh_gia)
SELECT 'Z01', 'Danh sách lệnh đã tạo',
       'E-001,L001,L002,L006,L007',
       IFNULL(GROUP_CONCAT(ma_lenh ORDER BY ma_lenh SEPARATOR ','), ''),
       IF(IFNULL(GROUP_CONCAT(ma_lenh ORDER BY ma_lenh SEPARATOR ','), '')
          = 'E-001,L001,L002,L006,L007', 'OK', 'SAI')
  FROM lenh;

-- Z02: TGD cuối cùng của từng khách
INSERT INTO test_ket_qua (ma_test, mo_ta, ky_vong, thuc_te, danh_gia)
SELECT CONCAT('Z02-', k.cif), 'TGD cuối cùng',
       CAST(x.ky_vong AS CHAR), CAST(k.tgd AS CHAR),
       IF(k.tgd = x.ky_vong, 'OK', 'SAI')
  FROM khach_hang k
  JOIN (SELECT 'CIF001' COLLATE utf8mb4_0900_bin AS cif, 100000000 AS ky_vong
        UNION ALL SELECT 'CIF002', 50001000
        UNION ALL SELECT 'CIF003', 0
        UNION ALL SELECT 'CIF004', 0
        UNION ALL SELECT 'CIF005', 0
        UNION ALL SELECT 'CIF006', 1000000
        UNION ALL SELECT 'CIF007', 0
        UNION ALL SELECT 'CIF008', 0) x ON x.cif = k.cif;

-- Z03: TGD = TGD ban đầu + tổng giá trị các lệnh (không bị cộng 2 lần)
INSERT INTO test_ket_qua (ma_test, mo_ta, ky_vong, thuc_te, danh_gia)
SELECT CONCAT('Z03-', t.cif), 'TGD = ban đầu + tổng lệnh',
       CAST(t.tinh_lai AS CHAR), CAST(t.tgd AS CHAR),
       IF(t.tgd = t.tinh_lai, 'OK', 'SAI')
  FROM (SELECT k.cif,
               k.tgd,
               IF(k.cif = 'CIF001', 80000000, 0)
                 + IFNULL(SUM(l.gia_tri_giao_dich), 0) AS tinh_lai
          FROM khach_hang k
          LEFT JOIN lenh l ON l.cif = k.cif
         GROUP BY k.cif, k.tgd) t;

-- Z04: session này không còn transaction / khóa nào
DO SLEEP(0.15);
INSERT INTO test_ket_qua (ma_test, mo_ta, ky_vong, thuc_te, danh_gia)
SELECT 'Z04', 'Không còn transaction mở trong session test', '0', CAST(COUNT(*) AS CHAR),
       IF(COUNT(*) = 0, 'OK', 'SAI')
  FROM information_schema.innodb_trx
 WHERE trx_mysql_thread_id = CONNECTION_ID();

-- ---------- Dọn dẹp trigger giả lập lỗi ----------
DROP TRIGGER IF EXISTS trg_test_loi_insert_lenh;
DROP TRIGGER IF EXISTS trg_test_loi_truoc_update_tgd;
DROP TRIGGER IF EXISTS trg_test_loi_sau_update_tgd;
SET @hmgd_test_loi = NULL;

-- ---------- Kết quả ----------
SELECT ma_test, danh_gia, mo_ta, dau_vao, ky_vong, thuc_te, thong_bao,
       so_lenh_moi, tgd_truoc, tgd_sau, con_trx
  FROM test_ket_qua
 ORDER BY id;

SELECT COUNT(*)                 AS tong_so_test,
       SUM(danh_gia = 'OK')     AS so_ok,
       SUM(danh_gia = 'SAI')    AS so_sai
  FROM test_ket_qua;


-- =====================================================
-- D. TEST ĐỒNG THỜI (THỦ CÔNG, NHIỀU SESSION)
-- =====================================================
-- KHÔNG dựa vào việc START TRANSACTION trong procedure commit ngầm.
-- Dùng một session "chặn" (Session A) giữ khóa bằng transaction riêng.
-- Session A KHÔNG gọi sp_dat_lenh. Session B, C gọi sp_dat_lenh với
-- autocommit = 1 và không có transaction mở (đúng hợp đồng). Khi A
-- COMMIT, B và C được giải phóng cùng lúc và thật sự tranh nhau khóa.
--
-- Chuẩn bị:
--   - Chạy phần A..Z ở trên trước (cần dữ liệu CIF004, CIF005, HMGD 2, 3).
--   - Mở 3 cửa sổ HeidiSQL riêng (chạy heidisql.exe 3 lần), mỗi cửa sổ là
--     một kết nối riêng tới cùng server. Gọi là A, B, C.
--   - Ở cả 3 cửa sổ chạy:  USE hmgd_db;
--   - Mỗi bước chạy đúng câu lệnh đó (bôi đen rồi Ctrl+F9).
--   - innodb_lock_wait_timeout mặc định 50 giây: làm bước tiếp theo trước
--     khi hết thời gian, nếu không B/C nhận lỗi 1205 (xem D6).
--
-- Sau MỖI test D, kiểm tra ở cửa sổ A (đã COMMIT):
--   SELECT cif, tgd FROM khach_hang WHERE cif IN ('CIF004', 'CIF005');
--   SELECT * FROM lenh WHERE cif IN ('CIF004', 'CIF005') ORDER BY id;
--   DO SLEEP(0.2);
--   SELECT trx_mysql_thread_id, trx_state, trx_rows_locked
--     FROM information_schema.innodb_trx;   -- kỳ vọng: không còn dòng nào
--
-- ---------------------------------------------------------------
-- D1. Hai session cùng CIF, mỗi lệnh 60tr, hạn mức 100tr
-- ---------------------------------------------------------------
-- A: START TRANSACTION;
-- A: SELECT tgd FROM khach_hang WHERE cif = 'CIF004' FOR UPDATE;
-- B: CALL sp_dat_lenh('CIF004', 'D1-B', 60000000, '2026-12-14 10:00:00.000', @kq, @ma, @tb);   -- treo
-- C: CALL sp_dat_lenh('CIF004', 'D1-C', 60000000, '2026-12-14 10:00:00.000', @kq, @ma, @tb);   -- treo
-- A: COMMIT;
-- B: SELECT @kq, @ma, @tb;
-- C: SELECT @kq, @ma, @tb;
-- Kỳ vọng: một bên YES / OK, bên còn lại NO / VUOT_HAN_MUC
--          ("TGD 60000000 + giá trị 60000000 = 120000000 > hạn mức 100000000").
--          TGD CIF004 = 60000000. Có đúng 1 lệnh của CIF004.
--
-- ---------------------------------------------------------------
-- D2. Hai session KHÁC CIF, CÙNG mã lệnh
-- ---------------------------------------------------------------
-- Session A chặn ở HMGD 2 (CIF004 và CIF005 cùng dùng HMGD 2), nên B và C
-- đều đã khóa xong khách hàng của mình và cùng chờ ở bước khóa HMGD.
-- A: START TRANSACTION;
-- A: SELECT * FROM danh_muc_hmgd WHERE id = 2 FOR UPDATE;
-- B: CALL sp_dat_lenh('CIF005', 'D2-X', 1000000, '2026-12-14 11:00:00.000', @kq, @ma, @tb);    -- treo
-- C: CALL sp_dat_lenh('CIF004', 'D2-X', 1000000, '2026-12-14 11:00:00.000', @kq, @ma, @tb);    -- treo
-- A: COMMIT;
-- B: SELECT @kq, @ma, @tb;
-- C: SELECT @kq, @ma, @tb;
-- Kỳ vọng: một bên YES / OK, bên còn lại NO / XUNG_DOT_MA_LENH
--          (bên thua chờ ở câu INSERT rồi nhận lỗi 1062, được procedure bắt
--          và ROLLBACK). Có đúng 1 lệnh D2-X. Chỉ TGD của bên thắng tăng 1tr.
--
-- ---------------------------------------------------------------
-- D3. Hai session CÙNG CIF, CÙNG mã lệnh, cùng dữ liệu (retry đồng thời)
-- ---------------------------------------------------------------
-- A: START TRANSACTION;
-- A: SELECT tgd FROM khach_hang WHERE cif = 'CIF004' FOR UPDATE;
-- B: CALL sp_dat_lenh('CIF004', 'D3-R', 1000000, '2026-12-14 12:00:00.000', @kq, @ma, @tb);    -- treo
-- C: CALL sp_dat_lenh('CIF004', 'D3-R', 1000000, '2026-12-14 12:00:00.000', @kq, @ma, @tb);    -- treo
-- A: COMMIT;
-- Kỳ vọng: một bên YES / OK, bên còn lại YES / DA_GHI_NHAN.
--          Có đúng 1 lệnh D3-R. TGD CIF004 chỉ tăng 1tr (1 lần).
--
-- ---------------------------------------------------------------
-- D4. HMGD bị giảm hạn mức đồng thời với đặt lệnh
-- ---------------------------------------------------------------
-- Ghi lại TGD hiện tại của CIF004 trước (sau D1..D3 khoảng 61-62tr).
-- A: START TRANSACTION;
-- A: UPDATE danh_muc_hmgd SET gia_tri = 50000000 WHERE id = 2;
-- B: CALL sp_dat_lenh('CIF004', 'D4-B', 1000000, '2026-12-14 13:00:00.000', @kq, @ma, @tb);    -- treo ở bước khóa HMGD
-- A: COMMIT;
-- B: SELECT @kq, @ma, @tb;
-- Kỳ vọng: NO / VUOT_HAN_MUC với hạn mức 50000000 (đọc giá trị MỚI, không
--          đọc giá trị cũ). Không có lệnh D4-B. TGD không đổi.
-- Khôi phục:
-- A: UPDATE danh_muc_hmgd SET gia_tri = 100000000 WHERE id = 2;
-- (Làm tương tự với thời hạn: UPDATE danh_muc_hmgd SET thoi_han = '2026-01-01'
--  WHERE id = 2; kỳ vọng NO / QUA_THOI_HAN. Nhớ khôi phục '2099-12-31'.)
--
-- ---------------------------------------------------------------
-- D5. Khách hàng bị chuyển sang HMGD khác đồng thời với đặt lệnh
-- ---------------------------------------------------------------
-- A: START TRANSACTION;
-- A: UPDATE khach_hang SET danh_muc_hmgd_id = 3 WHERE cif = 'CIF004';   -- HMGD 3 đã hết hạn
-- B: CALL sp_dat_lenh('CIF004', 'D5-B', 1000, '2026-12-14 14:00:00.000', @kq, @ma, @tb);       -- treo ở bước khóa khách hàng
-- A: COMMIT;
-- B: SELECT @kq, @ma, @tb;
-- Kỳ vọng: NO / QUA_THOI_HAN (dùng HMGD 3 mới). Không có lệnh D5-B.
-- Khôi phục:
-- A: UPDATE khach_hang SET danh_muc_hmgd_id = 2 WHERE cif = 'CIF004';
--
-- ---------------------------------------------------------------
-- D6. Lock wait timeout (lỗi SQL 1205)
-- ---------------------------------------------------------------
-- B: SET SESSION innodb_lock_wait_timeout = 3;
-- A: START TRANSACTION;
-- A: SELECT tgd FROM khach_hang WHERE cif = 'CIF004' FOR UPDATE;
-- B: CALL sp_dat_lenh('CIF004', 'D6-B', 1000, '2026-12-14 15:00:00.000', @kq, @ma, @tb);
--    => sau 3 giây: Error 1205 Lock wait timeout exceeded
-- B: DO SLEEP(0.2);
-- B: SELECT COUNT(*) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id = CONNECTION_ID();
--    => kỳ vọng 0 (procedure đã ROLLBACK, không còn transaction/khóa)
-- A: ROLLBACK;
-- B: SET SESSION innodb_lock_wait_timeout = 50;
-- Kỳ vọng: B nhận LỖI SQL (không phải NO). Không có lệnh D6-B. TGD không đổi.
--
-- ---------------------------------------------------------------
-- D7. Deadlock (lỗi SQL 1213) khi luồng khác khóa SAI THỨ TỰ
-- ---------------------------------------------------------------
-- Quy tắc khóa: khách hàng TRƯỚC, HMGD SAU. sp_dat_lenh tuân thủ quy tắc này,
-- nên các lệnh đặt với nhau không deadlock. Test này cho thấy chuyện gì xảy
-- ra khi một luồng quản trị khóa NGƯỢC thứ tự (HMGD trước, khách hàng sau).
-- A: START TRANSACTION;
-- A: UPDATE danh_muc_hmgd SET gia_tri = gia_tri WHERE id = 2;           -- khóa HMGD 2
-- B: CALL sp_dat_lenh('CIF004', 'D7-B', 1000, '2026-12-14 16:00:00.000', @kq, @ma, @tb);
--    => B khóa CIF004 rồi treo ở bước khóa HMGD 2
-- A: UPDATE khach_hang SET ma_khach_hang = ma_khach_hang WHERE cif = 'CIF004';   -- chờ B => vòng chờ
-- Kỳ vọng: MySQL phát hiện deadlock, một trong hai bên nhận lỗi 1213.
--   - Nếu B là nạn nhân: B nhận LỖI SQL 1213 (không phải NO), không có lệnh
--     D7-B, TGD không đổi. A chạy tiếp, sau đó A: ROLLBACK;
--   - Nếu A là nạn nhân: B chạy tiếp và trả YES / OK (hoặc NO nếu vượt hạn
--     mức). A: ROLLBACK;
-- Kết luận: mọi luồng cập nhật khách hàng + HMGD trong cùng transaction phải
-- khóa khách hàng TRƯỚC, HMGD SAU.
--
-- ---------------------------------------------------------------
-- D8. Khách hàng bị XÓA sau bước kiểm tra tồn tại, trước bước khóa
-- ---------------------------------------------------------------
-- CIF008 chưa có lệnh nào nên khóa ngoại cho phép xóa.
-- A: START TRANSACTION;
-- A: SELECT tgd FROM khach_hang WHERE cif = 'CIF008' FOR UPDATE;
-- B: CALL sp_dat_lenh('CIF008', 'D8-B', 1000, '2026-12-14 17:00:00.000', @kq, @ma, @tb);
--    => B qua bước 2 (COUNT(*) thấy CIF008) rồi treo ở bước khóa khách hàng
-- A: DELETE FROM khach_hang WHERE cif = 'CIF008';
-- A: COMMIT;
-- B: SELECT @kq, @ma, @tb;
-- Kỳ vọng: NO / CIF_KHONG_TON_TAI (nhánh NOT FOUND sau FOR UPDATE, không
--          phải lỗi SQL). Không có lệnh D8-B. B không còn transaction:
-- B: DO SLEEP(0.2);
-- B: SELECT COUNT(*) FROM information_schema.innodb_trx WHERE trx_mysql_thread_id = CONNECTION_ID();   -- 0
--
-- Muốn chạy lại phần D: chạy lại toàn bộ file 03_test.sql để reset dữ liệu.
