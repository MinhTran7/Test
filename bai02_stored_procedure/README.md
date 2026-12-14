# Stored Procedure: Check thời hạn và hạn mức giao dịch (MySQL)

## Đề bài

- **Danh mục HMGD**: ID, Giá trị, Thời hạn
- **Khách hàng**: ID, Mã khách hàng, CIF, TGD (Tổng giao dịch), Danh mục HMGD ID
- **Lệnh**: ID, Mã lệnh, CIF, Giá trị giao dịch, Ngày đặt lệnh

Yêu cầu:

1. **Check thời hạn**: Thời hạn HMGD >= Ngày đặt lệnh thì Pass, ngược lại Fail.
2. **Check hạn mức**: TGD + Giá trị giao dịch <= Hạn mức thì Pass, ngược lại Fail.
3. **Đặt lệnh**: Pass cả hai thì tạo lệnh, có ít nhất một Fail thì hủy lệnh.

## Cấu trúc thư mục

| File | Nội dung |
|---|---|
| `01_schema.sql` | Tạo database `hmgd_db` và 3 bảng |
| `02_procedures.sql` | 3 stored procedure |
| `03_test.sql` | Dữ liệu mẫu và các trường hợp kiểm thử |

## Cách chạy

Chạy lần lượt `01_schema.sql`, `02_procedures.sql`, `03_test.sql` trong MySQL (ví dụ bằng HeidiSQL).

```sql
CALL sp_dat_lenh('CIF001', 'L001', 10.125, '2026-12-14 09:30:15');
```

## Giả định và xử lý

- **TGD là tổng giá trị tích lũy** các lệnh đã tạo thành công. Mỗi khi tạo lệnh, TGD được cộng thêm giá trị lệnh đó.
- Hủy lệnh khi **có ít nhất một** điều kiện Fail, kể cả khi cả hai cùng Fail.
- Giá trị biên (`=`) được tính là **Pass**, đúng theo `>=` và `<=` của đề.
- CIF không tồn tại hoặc khách chưa được gán hạn mức: **Fail**.
- TGD bằng `NULL` được coi là `0`.
- Tiền lưu bằng `DECIMAL(18,3)` (3 chữ số thập phân), không dùng `FLOAT` để tránh sai số.
- Ngày đặt lệnh lưu bằng `DATETIME` (đến giây, không lưu mili giây). Thời hạn lưu bằng `DATE`.
- **Thời hạn tính hết ngày**: lệnh đặt bất kỳ giờ nào trong ngày hết hạn vẫn hợp lệ. Khi so sánh, dùng `DATE(ngay_dat_lenh)` để chỉ lấy phần ngày, vì nếu so trực tiếp thì MySQL hiểu thời hạn là `00:00:00` và lệnh đặt lúc 10h sáng ngày hết hạn sẽ bị Fail sai.
- Tạo lệnh và cập nhật TGD nằm trong **một transaction**: có lỗi thì hoàn tác toàn bộ.
- Dòng khách hàng được **khóa (`SELECT ... FOR UPDATE`)** trong lúc đặt lệnh, để hai lệnh đặt cùng lúc không cùng vượt qua kiểm tra hạn mức.

## Kết quả kiểm thử

Dữ liệu mẫu: hạn mức 100, thời hạn 31/12/2026. CIF001 có TGD = 80, CIF002 có TGD = NULL, CIF003 chưa gán hạn mức.

| TC | CIF | Giá trị | Thời điểm đặt | Thời hạn | Hạn mức | Kết quả |
|---|---|---|---|---|---|---|
| 1 | CIF001 | 10.125 | 2026-12-14 09:30:15 | PASS | PASS (90.125) | YES |
| 2 | CIF001 | 9.875 | 2026-12-31 10:00:00 | PASS (10h ngày hết hạn) | PASS (100, biên) | YES |
| 3 | CIF001 | 1 | 2026-12-14 11:00:00 | PASS | FAIL (101) | NO |
| 4 | CIF002 | 50 | 2027-01-01 08:00:00 | FAIL | PASS | NO |
| 5 | CIF002 | 200 | 2027-01-01 08:00:00 | FAIL | FAIL | NO |
| 6 | CIF002 | 50 | 2026-12-14 14:45:30 | PASS | PASS (TGD NULL) | YES |
| 7 | CIF003 | 10 | 2026-12-14 15:00:00 | FAIL | FAIL | NO |
| 8 | CIF999 | 10 | 2026-12-14 15:00:00 | FAIL | FAIL | NO |
