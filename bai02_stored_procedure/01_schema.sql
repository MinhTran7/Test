-- =====================================================
-- 01_schema.sql
-- Tạo database và 3 bảng: danh_muc_hmgd, khach_hang, lenh
-- Chạy file này ĐẦU TIÊN
-- =====================================================

CREATE DATABASE IF NOT EXISTS hmgd_db
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE hmgd_db;

-- Xóa bảng cũ (nếu có) để chạy lại từ đầu.
-- Xóa theo thứ tự bảng con trước, bảng cha sau vì có khóa ngoại.
DROP TABLE IF EXISTS lenh;
DROP TABLE IF EXISTS khach_hang;
DROP TABLE IF EXISTS danh_muc_hmgd;

-- 1. Bảng Danh mục hạn mức giao dịch
CREATE TABLE danh_muc_hmgd (
    id        INT AUTO_INCREMENT PRIMARY KEY,
    gia_tri   DECIMAL(18,3) NOT NULL,      -- Hạn mức giao dịch
    thoi_han  DATE          NOT NULL       -- Ngày hết hạn của hạn mức
) ENGINE = InnoDB;

-- 2. Bảng Khách hàng
CREATE TABLE khach_hang (
    id                INT AUTO_INCREMENT PRIMARY KEY,
    ma_khach_hang     VARCHAR(20)   NOT NULL UNIQUE,
    cif               VARCHAR(20)   NOT NULL UNIQUE,   -- Mã định danh duy nhất
    tgd               DECIMAL(18,3) NULL DEFAULT 0,    -- Tổng giao dịch tích lũy
    danh_muc_hmgd_id  INT           NULL,
    CONSTRAINT fk_kh_hmgd
        FOREIGN KEY (danh_muc_hmgd_id) REFERENCES danh_muc_hmgd(id)
) ENGINE = InnoDB;

-- 3. Bảng Lệnh
CREATE TABLE lenh (
    id                 INT AUTO_INCREMENT PRIMARY KEY,
    ma_lenh            VARCHAR(20)   NOT NULL UNIQUE,
    cif                VARCHAR(20)   NOT NULL,
    gia_tri_giao_dich  DECIMAL(18,3) NOT NULL,
    ngay_dat_lenh      DATETIME      NOT NULL,   -- Ngày giờ đặt lệnh
    CONSTRAINT fk_lenh_kh
        FOREIGN KEY (cif) REFERENCES khach_hang(cif)
) ENGINE = InnoDB;
