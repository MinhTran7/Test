-- =====================================================
-- 03_test.sql
-- Tạo dữ liệu mẫu và chạy các trường hợp kiểm thử.
-- Chạy file này SAU 02_procedures.sql.
-- Có thể chạy lại nhiều lần: dữ liệu được reset ở đầu file.
-- =====================================================

USE hmgd_db;

-- ---------- Reset dữ liệu ----------
SET FOREIGN_KEY_CHECKS = 0;
TRUNCATE TABLE lenh;
TRUNCATE TABLE khach_hang;
TRUNCATE TABLE danh_muc_hmgd;
SET FOREIGN_KEY_CHECKS = 1;

-- ---------- Dữ liệu mẫu ----------
-- Hạn mức 100, hết hạn ngày 31/12/2026
INSERT INTO danh_muc_hmgd (id, gia_tri, thoi_han) VALUES
    (1, 100, '2026-12-31');

-- CIF001: đã giao dịch 80
-- CIF002: khách mới, TGD = NULL
-- CIF003: chưa được gán hạn mức
INSERT INTO khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id) VALUES
    ('KH001', 'CIF001', 80,   1),
    ('KH002', 'CIF002', NULL, 1),
    ('KH003', 'CIF003', 0,    NULL);

-- ---------- Test từng procedure kiểm tra ----------
-- Kỳ vọng: PASS
CALL sp_check_thoi_han('CIF001', '2026-12-14 09:30:15', @kq);
SELECT 'SP1 - trong hạn' AS test_case, @kq AS ket_qua;

-- Kỳ vọng: PASS (đặt lúc 23:59:59 ngày hết hạn vẫn hợp lệ)
CALL sp_check_thoi_han('CIF001', '2026-12-31 23:59:59', @kq);
SELECT 'SP1 - giây cuối ngày hết hạn' AS test_case, @kq AS ket_qua;

-- Kỳ vọng: FAIL (đã sang ngày hôm sau)
CALL sp_check_thoi_han('CIF001', '2027-01-01 00:00:00', @kq);
SELECT 'SP1 - quá hạn' AS test_case, @kq AS ket_qua;

-- Kỳ vọng: PASS (80 + 20 = 100 <= 100)
CALL sp_check_han_muc('CIF001', 20, @kq);
SELECT 'SP2 - đúng bằng hạn mức' AS test_case, @kq AS ket_qua;

-- Kỳ vọng: FAIL (80 + 20.001 = 100.001 > 100)
CALL sp_check_han_muc('CIF001', 20.001, @kq);
SELECT 'SP2 - vượt hạn mức 0.001' AS test_case, @kq AS ket_qua;

-- ---------- Test đặt lệnh (chạy theo thứ tự vì TGD thay đổi) ----------
-- TC1: YES. TGD CIF001: 80 -> 90.125
CALL sp_dat_lenh('CIF001', 'L001', 10.125, '2026-12-14 09:30:15');

-- TC2: YES. Đặt lúc 10h sáng đúng ngày hết hạn,
--      đúng bằng hạn mức (90.125 + 9.875 = 100). TGD -> 100
CALL sp_dat_lenh('CIF001', 'L002', 9.875, '2026-12-31 10:00:00');

-- TC3: NO. Vượt hạn mức (100 + 1 = 101 > 100)
CALL sp_dat_lenh('CIF001', 'L003', 1, '2026-12-14 11:00:00');

-- TC4: NO. Quá hạn, hạn mức vẫn PASS
CALL sp_dat_lenh('CIF002', 'L004', 50, '2027-01-01 08:00:00');

-- TC5: NO. Cả hai cùng FAIL
CALL sp_dat_lenh('CIF002', 'L005', 200, '2027-01-01 08:00:00');

-- TC6: YES. Khách có TGD = NULL. TGD CIF002: NULL -> 50
CALL sp_dat_lenh('CIF002', 'L006', 50, '2026-12-14 14:45:30');

-- TC7: NO. Khách chưa được gán hạn mức
CALL sp_dat_lenh('CIF003', 'L007', 10, '2026-12-14 15:00:00');

-- TC8: NO. CIF không tồn tại
CALL sp_dat_lenh('CIF999', 'L008', 10, '2026-12-14 15:00:00');

-- ---------- Kiểm tra dữ liệu sau khi test ----------
-- Kỳ vọng: CIF001 tgd = 100.000, CIF002 tgd = 50.000, CIF003 tgd = 0.000
SELECT cif, tgd FROM khach_hang;

-- Kỳ vọng: chỉ có 3 lệnh L001, L002, L006, giữ nguyên số lẻ, ngày giờ đến giây
SELECT * FROM lenh;
