-- =====================================================
-- 01_schema.sql
-- Tạo database và 3 bảng: danh_muc_hmgd, khach_hang, lenh
-- Chạy file này ĐẦU TIÊN
--
-- !!! CẢNH BÁO: file này DROP TABLE và tạo lại toàn bộ bảng trong database
-- !!! hmgd_db. CHỈ chạy trên máy/database dùng để học hoặc test.
-- !!! TUYỆT ĐỐI KHÔNG chạy trên server có dữ liệu thật.
-- !!! Trước khi chạy, kiểm tra đang kết nối đúng server:
-- !!!     SELECT @@hostname, @@port, VERSION();
-- Yêu cầu: MySQL 8.0.16 trở lên (CHECK constraint mới được thực thi)
--
-- Quy ước kiểu dữ liệu (giao dịch VND):
--   Tiền          : DECIMAL(20,0)  - VND không có phần lẻ, không dùng FLOAT/DOUBLE
--   ID            : BIGINT UNSIGNED
--   CIF, mã KH, mã lệnh : VARCHAR(50)
--   Ngày đặt lệnh : DATETIME(3)    - đến mili giây, giờ Việt Nam (UTC+7)
--   Thời hạn      : DATE
--
-- Quy tắc mã định danh (CIF, mã khách hàng, mã lệnh):
--   - Chỉ gồm A-Z, 0-9, '_' và '-', dài 1..50 ký tự, CHỮ HOA.
--     CHECK viết dạng "không có ký tự bị cấm", không dùng ^...$:
--     với regex ICU, '$' có thể khớp trước LF ở cuối chuỗi, khiến mã có
--     ký tự xuống dòng lọt qua ràng buộc.
--   - Collation utf8mb4_0900_bin: so sánh theo byte, PHÂN BIỆT hoa thường,
--     KHÔNG bỏ qua dấu cách cuối chuỗi (NO PAD).
--     (utf8mb4_unicode_ci cũ coi 'cif001' = 'CIF001' và 'CIF001 ' = 'CIF001'.)
--   - Procedure chuẩn hóa đầu vào bằng UPPER() trước khi so sánh/lưu.
--     Backend phải áp dụng đúng quy tắc này.
-- =====================================================

SET NAMES utf8mb4;

-- SQL mode mặc định của MySQL 8.0. Procedure ghi nhớ sql_mode lúc được tạo,
-- nên cả 3 file đều đặt rõ để không phụ thuộc cấu hình máy chủ.
SET SESSION sql_mode = 'ONLY_FULL_GROUP_BY,STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION';

CREATE DATABASE IF NOT EXISTS hmgd_db
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_0900_bin;

-- Database đã tồn tại từ lần chạy trước (collation cũ) thì đổi lại.
-- Tham số kiểu chuỗi của procedure lấy collation mặc định của database
-- lúc tạo procedure, nên phải đổi TRƯỚC khi chạy 02_procedures.sql.
ALTER DATABASE hmgd_db
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_0900_bin;

USE hmgd_db;

-- Xóa bảng cũ (nếu có) để chạy lại từ đầu.
-- Xóa theo thứ tự bảng con trước, bảng cha sau vì có khóa ngoại.
-- (Trigger giả lập lỗi của 03_test.sql nằm trên các bảng này nên cũng bị xóa theo.)
DROP TABLE IF EXISTS test_ket_qua;
DROP TABLE IF EXISTS lenh;
DROP TABLE IF EXISTS khach_hang;
DROP TABLE IF EXISTS danh_muc_hmgd;

-- 1. Bảng Danh mục hạn mức giao dịch
CREATE TABLE danh_muc_hmgd (
    id        BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    gia_tri   DECIMAL(20,0)   NOT NULL,    -- Hạn mức giao dịch (VND)
    thoi_han  DATE            NOT NULL,    -- Ngày hết hạn của hạn mức
    CONSTRAINT chk_hmgd_gia_tri CHECK (gia_tri >= 0)
) ENGINE = InnoDB;

-- 2. Bảng Khách hàng
CREATE TABLE khach_hang (
    id                BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    ma_khach_hang     VARCHAR(50)     COLLATE utf8mb4_0900_bin NOT NULL UNIQUE,
    cif               VARCHAR(50)     COLLATE utf8mb4_0900_bin NOT NULL UNIQUE, -- Mã định danh duy nhất
    tgd               DECIMAL(20,0)   NOT NULL DEFAULT 0, -- Tổng giao dịch tích lũy, không cho NULL
    danh_muc_hmgd_id  BIGINT UNSIGNED NULL,              -- NULL = chưa được gán HMGD
    CONSTRAINT chk_kh_tgd CHECK (tgd >= 0),
    CONSTRAINT chk_kh_cif_dinh_dang
        CHECK (CHAR_LENGTH(cif) BETWEEN 1 AND 50
               AND NOT REGEXP_LIKE(cif, '[^A-Z0-9_-]', 'c')),
    CONSTRAINT chk_kh_ma_kh_dinh_dang
        CHECK (CHAR_LENGTH(ma_khach_hang) BETWEEN 1 AND 50
               AND NOT REGEXP_LIKE(ma_khach_hang, '[^A-Z0-9_-]', 'c')),
    CONSTRAINT fk_kh_hmgd
        FOREIGN KEY (danh_muc_hmgd_id) REFERENCES danh_muc_hmgd(id)
) ENGINE = InnoDB;

-- 3. Bảng Lệnh
CREATE TABLE lenh (
    id                 BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    ma_lenh            VARCHAR(50)     COLLATE utf8mb4_0900_bin NOT NULL UNIQUE, -- Khóa idempotency
    cif                VARCHAR(50)     COLLATE utf8mb4_0900_bin NOT NULL,
    gia_tri_giao_dich  DECIMAL(20,0)   NOT NULL,
    ngay_dat_lenh      DATETIME(3)     NOT NULL,          -- Ngày giờ đặt lệnh, đến mili giây
    CONSTRAINT chk_lenh_gia_tri CHECK (gia_tri_giao_dich > 0),
    CONSTRAINT chk_lenh_ma_dinh_dang
        CHECK (CHAR_LENGTH(ma_lenh) BETWEEN 1 AND 50
               AND NOT REGEXP_LIKE(ma_lenh, '[^A-Z0-9_-]', 'c')),
    CONSTRAINT fk_lenh_kh
        FOREIGN KEY (cif) REFERENCES khach_hang(cif)
) ENGINE = InnoDB;
