# Stored Procedure: Check thời hạn và hạn mức giao dịch (MySQL 8)

> **Trạng thái kiểm thử:** code và bộ test được viết và rà soát thủ công,
> **chưa được thực thi trên MySQL bởi người viết** (môi trường soạn thảo không có
> MySQL). Mọi kết quả trong README là **kỳ vọng**, không phải kết quả đã chạy.
> Kết quả thật là bảng `test_ket_qua` sau khi bạn chạy `03_test.sql`.

> ⚠️ **`01_schema.sql` DROP và tạo lại toàn bộ bảng trong `hmgd_db`.** Chỉ chạy
> trên máy hoặc database dùng để học/test, **không bao giờ** chạy trên server có
> dữ liệu thật. Trước khi chạy, kiểm tra đang kết nối đúng server:
> `SELECT @@hostname, @@port, VERSION();`

## Đề bài

- **Danh mục HMGD**: ID, Giá trị, Thời hạn
- **Khách hàng**: ID, Mã khách hàng, CIF, TGD (Tổng giao dịch), Danh mục HMGD ID
- **Lệnh**: ID, Mã lệnh, CIF, Giá trị giao dịch, Ngày đặt lệnh

1. **Check thời hạn**: Thời hạn HMGD >= Ngày đặt lệnh thì PASS, ngược lại FAIL.
2. **Check hạn mức**: TGD + Giá trị giao dịch <= Hạn mức thì PASS, ngược lại FAIL.
3. **Đặt lệnh**: PASS cả hai thì tạo lệnh, có ít nhất một FAIL thì hủy lệnh.

## Cấu trúc thư mục

| File | Nội dung |
|---|---|
| `01_schema.sql` | Tạo database `hmgd_db` và 3 bảng |
| `02_procedures.sql` | 3 stored procedure |
| `03_test.sql` | Dữ liệu mẫu, test tự động, hướng dẫn test đồng thời |

## Cấu trúc database

| Bảng | Cột | Kiểu | Ràng buộc |
|---|---|---|---|
| `danh_muc_hmgd` | `id` | `BIGINT UNSIGNED` | PK, tự tăng |
| | `gia_tri` | `DECIMAL(20,0)` | `NOT NULL`, `CHECK >= 0` |
| | `thoi_han` | `DATE` | `NOT NULL` |
| `khach_hang` | `id` | `BIGINT UNSIGNED` | PK, tự tăng |
| | `ma_khach_hang` | `VARCHAR(50)` bin | `NOT NULL`, `UNIQUE`, `CHECK` định dạng mã |
| | `cif` | `VARCHAR(50)` bin | `NOT NULL`, `UNIQUE`, `CHECK` định dạng mã |
| | `tgd` | `DECIMAL(20,0)` | `NOT NULL DEFAULT 0`, `CHECK >= 0` |
| | `danh_muc_hmgd_id` | `BIGINT UNSIGNED` | `NULL` = chưa gán; FK → `danh_muc_hmgd.id` |
| `lenh` | `id` | `BIGINT UNSIGNED` | PK, tự tăng |
| | `ma_lenh` | `VARCHAR(50)` bin | `NOT NULL`, `UNIQUE` (khóa idempotency), `CHECK` định dạng mã |
| | `cif` | `VARCHAR(50)` bin | `NOT NULL`; FK → `khach_hang.cif` |
| | `gia_tri_giao_dich` | `DECIMAL(20,0)` | `NOT NULL`, `CHECK > 0` |
| | `ngay_dat_lenh` | `DATETIME(3)` | `NOT NULL` |

- Khóa ngoại dùng hành vi mặc định `RESTRICT`: không xóa được khách đã có lệnh, không xóa được HMGD đang được gán (test S17, S19).
- Index: mọi truy vấn trong procedure đều đi qua index sẵn có: `khach_hang.cif` (UNIQUE), `lenh.ma_lenh` (UNIQUE), `danh_muc_hmgd.id` (PK). `lenh.cif` và `khach_hang.danh_muc_hmgd_id` có index do khóa ngoại tự tạo. Không cần thêm index.
- `CHECK` cho ra `NULL` thì được coi là đạt. Ở đây mọi cột có `CHECK` đều `NOT NULL`, nên `NULL` không lọt qua được (test S01, S14, S16).

## Stored Procedure

| Procedure | Đầu vào | Đầu ra (OUT) | Ghi dữ liệu |
|---|---|---|---|
| `sp_check_thoi_han` | `p_cif VARCHAR(255)`, `p_ngay_dat_lenh DATETIME(3)` | `p_ket_qua` (`PASS`/`FAIL`), `p_ma_loi`, `p_ly_do` | Không. Đọc bằng `FOR SHARE` |
| `sp_check_han_muc` | `p_cif VARCHAR(255)`, `p_gia_tri_giao_dich DECIMAL(65,30)` | `p_ket_qua` (`PASS`/`FAIL`), `p_ma_loi`, `p_ly_do` | Không. Đọc bằng `FOR SHARE` |
| `sp_dat_lenh` | `p_cif`, `p_ma_lenh` (`VARCHAR(255)`), `p_gia_tri_giao_dich DECIMAL(65,30)`, `p_ngay_dat_lenh DATETIME(3)` | `p_ket_qua` (`YES`/`NO`), `p_ma_loi`, `p_thong_bao` | `INSERT lenh` + `UPDATE khach_hang.tgd`, trong 1 transaction |

`sp_check_thoi_han` và `sp_check_han_muc` dùng locking read (`FOR SHARE`). Nếu gọi riêng đúng lúc một lệnh khác đang giữ khóa khách hàng, chúng sẽ **chờ** lệnh đó kết thúc rồi mới trả kết quả.

## Môi trường

| Mục | Giá trị |
|---|---|
| MySQL | **8.0.16 trở lên** (cần `CHECK` constraint và `REGEXP_LIKE`) |
| Engine | InnoDB |
| Bộ ký tự / collation | `utf8mb4` / `utf8mb4_0900_bin` (database và các cột mã) |
| SQL mode | `ONLY_FULL_GROUP_BY,STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION` (mặc định của 8.0), được đặt ở đầu cả 3 file. Procedure ghi nhớ sql_mode lúc tạo. |
| Isolation level | Mặc định `REPEATABLE READ`. TGD, hạn mức, thời hạn đều đọc bằng **locking read** (`FOR UPDATE`, `FOR SHARE`), luôn là bản mới nhất đã COMMIT. Riêng bước kiểm tra mã lệnh trùng là đọc thường, nhưng chạy **sau** các khóa; với `REPEATABLE READ`, snapshot được tạo ở lần đọc thường đầu tiên, tức là sau khi đã có khóa. Với `READ COMMITTED` thì mỗi câu đọc bản mới nhất. Cả hai mức đều đúng. |
| Quyền để chạy test | `PROCESS` (đọc `information_schema.innodb_trx`), `TRIGGER` (trigger giả lập lỗi). Chạy bằng root là đủ. |

## Cách chạy

Chạy **đúng thứ tự** (HeidiSQL: File → Load SQL file → F9):

1. `01_schema.sql`: tạo database, đổi collation, tạo lại 3 bảng.
2. `02_procedures.sql`: tạo 3 procedure. **Phải chạy sau 01**, vì tham số chuỗi của procedure lấy collation của database tại lúc tạo.
3. `03_test.sql`: reset dữ liệu và chạy test tự động. Hai tab kết quả cuối cùng: danh sách test và tổng hợp `tong_so_test / so_ok / so_sai`.
4. Phần D trong `03_test.sql`: test đồng thời, làm tay theo hướng dẫn trong file.

Cách gọi:

```sql
CALL sp_dat_lenh('CIF001', 'L001', 10000000, '2026-12-14 09:30:15.123', @kq, @ma, @tb);
SELECT @kq, @ma, @tb;    -- YES | OK | Tạo lệnh thành công

CALL sp_check_thoi_han('CIF001', '2026-12-14 09:30:15.123', @kq, @ma, @ly_do);
CALL sp_check_han_muc ('CIF001', 10000000,                  @kq, @ma, @ly_do);
```

## Nghiệp vụ (giữ nguyên)

1. TGD là tổng giá trị giao dịch **tích lũy**, không reset theo kỳ.
2. `Thời hạn HMGD >= DATE(ngày đặt lệnh)` thì PASS. Thời hạn tính **hết ngày**, nên lệnh lúc `23:59:59.999` của ngày hết hạn vẫn PASS.
3. `TGD + giá trị <= hạn mức` thì PASS. Bằng đúng hạn mức vẫn PASS.
4. Chỉ khi **cả hai PASS** mới tạo lệnh, và chỉ khi tạo lệnh thành công mới cộng TGD, **đúng một lần**, trong **cùng transaction** với `INSERT` lệnh.
5. Có bất kỳ FAIL nào thì không tạo lệnh, không đổi TGD.

## Quy tắc dữ liệu

### Tiền (VND)

- Cột: `DECIMAL(20,0)`, tức số nguyên đồng, tối đa `99 999 999 999 999 999 999`. Không dùng `FLOAT`/`DOUBLE`.
- `CHECK`: hạn mức `>= 0`, TGD `>= 0`, giá trị giao dịch `> 0`. TGD `NOT NULL DEFAULT 0`.
- **Tham số tiền của procedure là `DECIMAL(65,30)`**, không phải `DECIMAL(20,0)`. Lý do: nếu là `DECIMAL(20,0)`, MySQL làm tròn `1000.5` thành `1001` (và `0.4` thành `0`) **trước** khi procedure chạy, nên procedure không thể biết đầu vào có phần lẻ. Với `DECIMAL(65,30)`, procedure tự kiểm tra:
  `NULL` → `GIA_TRI_TRONG`, `<= 0` → `GIA_TRI_KHONG_DUONG`, có phần lẻ → `GIA_TRI_CO_PHAN_LE`, `> 99…99 (20 chữ số)` → `GIA_TRI_VUOT_MIEN`. Sau đó mới chuyển về `DECIMAL(20,0)`.
- Giới hạn còn lại của `DECIMAL(65,30)`:
  - Phần lẻ dài hơn **30** chữ số vẫn bị làm tròn khi gán tham số (ví dụ `1000.0000000000000000000000000000004` được coi là `1000`).
  - Phần nguyên dài hơn **35** chữ số gây lỗi SQL `1264` khi gán tham số.
  - Chuỗi không phải số gây lỗi SQL `1366`/`1265` khi gán tham số.
- Tràn số: phép `TGD + giá trị` trong so sánh dùng DECIMAL có độ chính xác lớn hơn nên không tràn. `UPDATE tgd = tgd + giá trị` chỉ chạy khi tổng `<=` hạn mức, mà hạn mức nằm trong `DECIMAL(20,0)`, nên cột TGD không tràn.

### CIF, mã khách hàng, mã lệnh

- Định dạng: chỉ `A-Z`, `0-9`, `_`, `-`, dài 1..50, **lưu chữ hoa** (có `CHECK` bằng `REGEXP_LIKE` ở database).
- Phân loại đầu vào, giống hệt nhau ở cả 3 procedure, cho cả CIF và mã lệnh:

  | Đầu vào | Kết quả | Biểu thức |
  |---|---|---|
  | `NULL` | `*_TRONG` | `x IS NULL` |
  | `''`, hoặc chỉ có dấu cách / tab / CR / LF / VT / FF / NBSP | `*_TRONG` | `NOT REGEXP_LIKE(x, '[^[:space:]]')` |
  | dài hơn 50 ký tự | `*_QUA_DAI` | `CHAR_LENGTH(x) > 50` |
  | có ít nhất 1 ký tự ngoài `A-Z a-z 0-9 _ -` (kể cả khoảng trắng lẫn trong mã, LF ở cuối, chữ có dấu) | `*_KHONG_HOP_LE` | `REGEXP_LIKE(x, '[^A-Za-z0-9_-]', 'c')` |
  | còn lại | hợp lệ, chuẩn hóa `UPPER()` | |

  `NULL`, chuỗi rỗng và chuỗi toàn khoảng trắng cố ý **chung một mã** `*_TRONG`, vì về nghiệp vụ cả ba đều là "không có giá trị". Test vẫn kiểm tra riêng từng loại.
- **Vì sao không dùng `'^\\s*$'` hay `'^[A-Za-z0-9_-]+$'`:**
  1. *Escaping hai tầng.* Chuỗi SQL `'^\\s*$'` qua tầng chuỗi SQL thành regex `^\s*$` (`\\` thành `\`), rồi regex ICU mới hiểu `\s` là khoảng trắng. Kết quả phụ thuộc `sql_mode` (`NO_BACKSLASH_ESCAPES`). Nếu bị nhân đôi thành `'^\\\\s*$'` thì regex lại có nghĩa "một dấu `\` rồi đến các chữ `s`": chuỗi `'   '` không còn bị coi là trống (test C19, C25 sẽ ra `SAI`). Bản hiện tại **không còn dấu `\`** trong thân procedure (test R03 kiểm tra trên server).
  2. *Dấu neo `$`.* Theo tài liệu ICU (thư viện regex của MySQL 8), khi không bật multiline, `$` khớp cả **trước ký tự xuống dòng ở cuối chuỗi**, nên `'L001' + LF` có thể lọt qua `^...+$`, kể cả `CHECK` của schema. Dạng "tìm ký tự bị cấm" không cần neo. Test R13 ghi lại hành vi thật trên server của bạn; các test A28, B18, C44, C45, C48, S06, S13 bảo đảm LF ở cuối luôn bị từ chối.
- Collation `utf8mb4_0900_bin`: phân biệt hoa thường và **không** bỏ qua dấu cách cuối chuỗi. Collation cũ `utf8mb4_unicode_ci` coi `'cif001' = 'CIF001'` và `'CIF001 ' = 'CIF001'`, khiến `UNIQUE` và phép so sánh khác với quy tắc của backend.
- Procedure **chuẩn hóa** đầu vào bằng `UPPER()`, nên `'cif001'` được hiểu là `'CIF001'`. Procedure **không tự cắt khoảng trắng**: có dấu cách, tab, CR, LF hay NBSP thì bị từ chối (`*_KHONG_HOP_LE`), còn chỉ toàn khoảng trắng thì là `*_TRONG`.
- Tham số chuỗi là `VARCHAR(255)` để chuỗi dài 51..255 ký tự vẫn vào được procedure và bị từ chối bằng lỗi nghiệp vụ `*_QUA_DAI`. Từ 256 ký tự trở lên gây lỗi SQL `1406` khi gán tham số.
- **Backend phải áp dụng đúng quy tắc này** (chữ hoa, regex trên) để database và backend so sánh giống nhau.

### Ngày giờ

- `ngay_dat_lenh`: `DATETIME(3)`, đến mili giây. `thoi_han`: `DATE`.
- **Timezone:** `DATETIME` không lưu múi giờ và MySQL không tự chuyển đổi. Quy ước: `ngay_dat_lenh` là **giờ Việt Nam (UTC+7)**. Backend chuyển về giờ Việt Nam trước khi gọi (ví dụ dùng `LocalDateTime` theo `Asia/Ho_Chi_Minh`). Procedure không dùng `NOW()`.
- Phần lẻ giây dài hơn 3 chữ số bị MySQL **làm tròn**: `23:59:59.9995` thành `00:00:00.000` của **ngày hôm sau** (test A04). Backend phải gửi tối đa 3 chữ số, cắt chứ không làm tròn.
- Ngày không tồn tại (`2026-02-30`), tháng 13, sai định dạng, ngoài miền `1000..9999` gây lỗi SQL `1292` khi gán tham số (strict mode). Lưu ý MySQL chấp nhận nhiều kiểu dấu phân cách (ví dụ `2026/12/14`); backend nên truyền kiểu ngày giờ chứ không truyền chuỗi.
- Phòng thủ khi chạy không strict: ngày `< 1000-01-01` (ví dụ `0000-00-00`) bị từ chối với mã `NGAY_KHONG_HOP_LE`.

## Lỗi nghiệp vụ và lỗi SQL

### Kết quả trả về

| Procedure | OUT | Giá trị |
|---|---|---|
| `sp_check_thoi_han`, `sp_check_han_muc` | `p_ket_qua`, `p_ma_loi`, `p_ly_do` | `PASS`/`FAIL`, mã, mô tả |
| `sp_dat_lenh` | `p_ket_qua`, `p_ma_loi`, `p_thong_bao` | `YES`/`NO`, mã (nhiều mã nối bằng dấu phẩy), mô tả |

`sp_dat_lenh` **không còn trả result set**; kết quả nằm trong tham số OUT để backend đọc trực tiếp. Khi có lỗi SQL, **các tham số OUT không được gán**: backend phải xử lý exception, không đọc OUT.

### Mã lỗi nghiệp vụ (không phát sinh lỗi SQL)

| Nhóm | Mã |
|---|---|
| Thành công | `OK`, `DA_GHI_NHAN` (request gửi lại, xem Idempotency) |
| CIF | `CIF_TRONG`, `CIF_QUA_DAI`, `CIF_KHONG_HOP_LE`, `CIF_KHONG_TON_TAI` |
| Mã lệnh | `MA_LENH_TRONG`, `MA_LENH_QUA_DAI`, `MA_LENH_KHONG_HOP_LE`, `XUNG_DOT_MA_LENH` |
| Giá trị | `GIA_TRI_TRONG`, `GIA_TRI_KHONG_DUONG`, `GIA_TRI_CO_PHAN_LE`, `GIA_TRI_VUOT_MIEN` |
| Ngày | `NGAY_TRONG`, `NGAY_KHONG_HOP_LE` |
| HMGD | `CHUA_GAN_HMGD`, `HMGD_KHONG_TON_TAI`, `HMGD_THIEU_DU_LIEU` |
| Điều kiện | `QUA_THOI_HAN`, `VUOT_HAN_MUC` |

### Cách xử lý từng loại điều kiện

| Điều kiện | Xử lý |
|---|---|
| `NOT FOUND` (`SELECT … INTO` không có dòng) | `CONTINUE HANDLER` chỉ bật cờ. Cờ được reset trước mỗi `SELECT … INTO` cần kiểm tra, rồi trả lỗi nghiệp vụ rõ ràng (CIF không tồn tại / bị xóa giữa các bước). |
| Kiểm tra tồn tại | `SELECT COUNT(*) INTO` luôn trả về 1 dòng nên không bao giờ NOT FOUND. |
| Khách chưa gán HMGD, HMGD không tồn tại | `LEFT JOIN` nên luôn có 1 dòng; phân biệt `danh_muc_hmgd_id IS NULL` (chưa gán) với `h.id IS NULL` (không tồn tại). |
| Nhiều dòng ngoài dự kiến (lỗi 1172) | Không bắt. `cif` là `UNIQUE` nên không xảy ra; nếu dữ liệu hỏng, lỗi được ném ra. |
| Trùng mã lệnh khi `INSERT` (1062) | Handler `EXIT FOR 1062` **chỉ nằm trong block bọc câu `INSERT`**: ROLLBACK, trả `NO / XUNG_DOT_MA_LENH`. Không che 1062 ở chỗ khác. |
| Mọi `SQLEXCEPTION` khác: deadlock 1213, lock wait timeout 1205, vi phạm `CHECK` 3819, lỗi dữ liệu/tràn số 1264/1366, `SIGNAL` 1644… | `EXIT HANDLER FOR SQLEXCEPTION`: **chỉ ROLLBACK transaction do procedure mở** (cờ `v_trx_cua_minh`), rồi `RESIGNAL` lỗi gốc. **Không** đổi thành `NO`. |
| Lỗi chuyển đổi tham số (1292, 1366, 1264, 1406) | Xảy ra khi gán tham số, **trước** khi thân procedure chạy. Handler trong procedure **không bắt được**; bên gọi nhận trực tiếp. Không có gì được ghi. |

Thứ tự ưu tiên handler: handler trong block trong cùng (1062 quanh `INSERT`) được xét trước. Trong cùng một block, handler theo mã lỗi cụ thể được ưu tiên hơn `SQLEXCEPTION`. `NOT FOUND` (SQLSTATE `02`) không thuộc `SQLEXCEPTION`, nên hai handler này không che lẫn nhau. `sp_check_thoi_han` và `sp_check_han_muc` có handler `NOT FOUND` riêng và không có handler `SQLEXCEPTION`, nên lỗi SQL bên trong chúng lan lên `sp_dat_lenh`, được ROLLBACK và ném ra.

## Transaction

### Chọn mô hình: procedure tự quản lý transaction

MySQL không có transaction lồng nhau: `START TRANSACTION` khi đang có transaction sẽ **COMMIT ngầm** transaction cũ. Có hai cách thiết kế:

| | Procedure tự quản lý (đã chọn) | Backend quản lý (Spring `@Transactional`) |
|---|---|---|
| Ai gọi `START/COMMIT/ROLLBACK` | `sp_dat_lenh` | Spring, procedure không gọi |
| Ưu điểm | Gọi được từ bất kỳ client nào (HeidiSQL, test SQL, nhiều backend) mà vẫn đúng nghiệp vụ; logic khóa và rollback nằm trọn một chỗ | Gộp được nhiều thao tác khác vào cùng transaction |
| Nhược điểm | Không gộp được vào transaction lớn hơn của backend | Đúng hay sai phụ thuộc mọi caller; gọi từ HeidiSQL với autocommit thì mỗi câu tự commit, mất tính nguyên tử |

Bài tập này được chạy và chấm trực tiếp bằng SQL, nên chọn **procedure tự quản lý**.

### Hợp đồng với bên gọi

- Bên gọi **phải** dùng `autocommit = 1` và **không** có transaction đang mở.
- `autocommit = 0` (trường hợp của Spring `@Transactional`): `sp_dat_lenh` từ chối ngay bằng lỗi SQL `45000/1644` **trước khi** làm gì, và **không** rollback transaction của bên gọi (test C38).
- Spring Boot: gọi `sp_dat_lenh` **ngoài** `@Transactional`, hoặc với `Propagation.NOT_SUPPORTED`.
- **Giới hạn:** `START TRANSACTION` thủ công với `autocommit = 1` rồi `CALL` thì **không phát hiện được** (MySQL không có biến session đáng tin cậy cho việc này; `information_schema.innodb_trx` cần quyền `PROCESS` và bị cache 0,1 giây). Trường hợp này transaction của bên gọi bị commit ngầm. Đây là vi phạm hợp đồng.

### Luồng trong `sp_dat_lenh`

0. Kiểm tra hợp đồng (`@@autocommit`).
1. Kiểm tra và chuẩn hóa đầu vào (ngoài transaction).
2. Kiểm tra CIF tồn tại (ngoài transaction, `COUNT(*)`).
3. `START TRANSACTION`.
4. `SELECT … FROM khach_hang … FOR UPDATE`: **khóa khách hàng trước khi đọc TGD**. Không thấy (bị xóa sau bước 2) thì ROLLBACK, trả `CIF_KHONG_TON_TAI`.
5. `SELECT … FROM danh_muc_hmgd … FOR SHARE`: khóa HMGD.
6. Idempotency: tìm mã lệnh trong bảng `lenh`.
7. `CALL sp_check_thoi_han`, `CALL sp_check_han_muc` (đọc bằng `FOR SHARE`).
8. PASS–PASS: `INSERT` lệnh → `UPDATE tgd = tgd + giá trị` (câu duy nhất cập nhật TGD) → kiểm tra `ROW_COUNT() = 1` → `COMMIT`. Có FAIL thì `ROLLBACK`.

Lỗi ở bất kỳ bước nào từ 4 đến 8 (kể cả sau `INSERT` trước `UPDATE`, hay sau `UPDATE` trước `COMMIT`) đều ROLLBACK cả `INSERT` lẫn `UPDATE` và ném lỗi ra. Sau đó session không còn transaction hay khóa. Các tình huống này được kiểm tra bằng trigger giả lập lỗi ở test E01–E04.

## Đồng thời và thứ tự khóa

- **Thứ tự khóa thống nhất: khách hàng → HMGD.** Mọi luồng ghi đụng cả hai bảng trong một transaction phải theo thứ tự này. Test D7 minh họa deadlock khi một luồng khóa ngược thứ tự.
- **Cùng CIF:** request thứ hai chờ ở bước 4, nên không thể có hai lệnh cùng PASS rồi cùng vượt hạn mức (D1).
- **Đổi HMGD của khách** trong lúc đặt lệnh: bị chặn bởi khóa khách hàng ở bước 4. Ngược lại, lệnh đến sau đọc HMGD mới (D5).
- **Đổi hạn mức hoặc thời hạn của HMGD:** khóa `FOR SHARE` ở bước 5 được giữ tới hết transaction, nên SP1 và SP2 đọc **cùng một trạng thái HMGD** và không ai sửa được HMGD giữa hai lần đọc. Một cập nhật HMGD đang chạy thì lệnh phải chờ rồi đọc giá trị mới (D4). Nhiều lệnh dùng chung HMGD vẫn chạy song song vì khóa S tương thích với nhau.
- **Khác CIF, cùng mã lệnh:** bên `INSERT` sau chờ bên trước, rồi nhận 1062 và trả `XUNG_DOT_MA_LENH` (D2). Kiểm tra trùng ở bước 6 dùng đọc thường, không dùng `FOR SHARE`, để tránh gap lock gây deadlock giữa hai request này.
- **Deadlock (1213) và lock wait timeout (1205):** là lỗi SQL, được ROLLBACK và ném ra. Backend **có thể gửi lại cùng request** một cách an toàn nhờ idempotency.

## Idempotency

Mã lệnh là khóa idempotency (`UNIQUE`). Ở bước 6, sau khi đã khóa:

| Tình huống | Kết quả |
|---|---|
| Mã lệnh đã có, **cùng** CIF + giá trị + thời điểm | `YES / DA_GHI_NHAN`: không tạo thêm, **không cộng TGD lần 2**. Trả kết quả này kể cả khi đánh giá lại sẽ FAIL (TGD đã chạm hạn mức) (C32–C34). |
| Mã lệnh đã có, **khác** CIF, giá trị hoặc thời điểm | `NO / XUNG_DOT_MA_LENH` (C35–C37) |
| Hai request cùng mã lệnh, cùng CIF, đồng thời | Bị xếp hàng ở khóa khách hàng: một `OK`, một `DA_GHI_NHAN` (D3) |

Tình huống *đã COMMIT nhưng backend mất kết nối và gửi lại*: backend phải gửi lại **đúng mã lệnh cũ**. Nếu backend sinh mã lệnh mới cho mỗi lần thử lại, database không thể nhận ra đó là request trùng.

## Quyền cập nhật TGD

TGD chỉ đúng khi **mọi** thay đổi đi qua `sp_dat_lenh`: một câu `UPDATE`, trong cùng transaction với `INSERT` lệnh, sau khi khóa khách hàng. Nếu một luồng khác sửa TGD trực tiếp, bất biến *TGD = TGD ban đầu + tổng lệnh* bị phá, và lần đặt lệnh sau sẽ kiểm tra hạn mức trên một con số sai. Khuyến nghị (chưa đưa vào script):

```sql
-- User của ứng dụng chỉ được gọi procedure, không được UPDATE bảng trực tiếp
CREATE USER 'hmgd_app'@'%' IDENTIFIED BY '...';
GRANT EXECUTE ON PROCEDURE hmgd_db.sp_dat_lenh       TO 'hmgd_app'@'%';
GRANT EXECUTE ON PROCEDURE hmgd_db.sp_check_thoi_han TO 'hmgd_app'@'%';
GRANT EXECUTE ON PROCEDURE hmgd_db.sp_check_han_muc  TO 'hmgd_app'@'%';
```

Procedure mặc định chạy với quyền của người tạo (`SQL SECURITY DEFINER`), nên user ứng dụng không cần quyền `UPDATE` trên bảng.

## Kiểm thử

### Phân loại

| Loại | Nội dung | Cách chạy |
|---|---|---|
| **Tự động** (124 lời gọi + các dòng R, Z) | A01–A29 (SP1), B01–B19 (SP2), C01–C49 (SP3), E01–E04 (giả lập lỗi SQL giữa transaction), S01–S19 (ràng buộc schema), R00–R13 (procedure đã cài + hành vi regex trên server), Z01–Z04 (kiểm tra toàn cục) | F9 cả file `03_test.sql`, xem bảng `test_ket_qua` |
| **Thủ công, nhiều session** | D1–D8: cùng CIF, cùng mã lệnh khác CIF, retry đồng thời, đổi hạn mức/thời hạn đồng thời, đổi HMGD của khách đồng thời, lock wait timeout, deadlock, khách bị xóa giữa chừng | Theo hướng dẫn ở cuối `03_test.sql`, cần 2–3 cửa sổ HeidiSQL **riêng** (chạy `heidisql.exe` nhiều lần). Không thay được bằng chạy tuần tự trong một session. |
| **Chỉ phân tích, không có test** | `START TRANSACTION` thủ công rồi `CALL` (không phát hiện được); phần lẻ dài hơn 30 chữ số; `KILL QUERY` hoặc client timeout giữa transaction | Xem mục Giới hạn |

Bảng `test_ket_qua` có đủ: `ma_test`, `mo_ta` (mục đích), `dau_vao` (dữ liệu đầu vào; ký tự điều khiển hiện dạng `<TAB>`, `<LF>`, `<CR>`, `<VT>`, `<NBSP>`), `ky_vong`, `thuc_te`, `danh_gia` (`OK` = PASS, `SAI` = FAIL), `thong_bao`.

### Mỗi test tự động kiểm tra cả trạng thái dữ liệu

Trước và sau mỗi lời gọi, test chụp **toàn bộ** trạng thái: số lệnh, tổng TGD **của mọi khách**, số khách, chữ ký của danh mục HMGD và việc gán HMGD.

1. Kết quả (`YES/NO:mã`, `PASS/FAIL:mã`) hoặc mã lỗi SQL (`SQL_ERROR:mã`) đúng kỳ vọng.
2. `sp_dat_lenh` trả `YES:OK`: đúng 1 lệnh mới; TGD của CIF đó **và** tổng TGD toàn bảng đều tăng đúng bằng giá trị (không cộng 2 lần, không cộng nhầm khách khác); HMGD không đổi.
3. Mọi trường hợp khác (`NO`, `DA_GHI_NHAN`, `FAIL`, lỗi SQL, vi phạm ràng buộc): **không có gì thay đổi** (không ghi dở dang).
4. `sp_dat_lenh`: `con_trx = 0`, tức không còn transaction hay khóa (đọc `information_schema.innodb_trx` sau khi chờ 0,15 giây để vượt qua cache 0,1 giây).

### Mapping với danh sách yêu cầu

| Yêu cầu | Test |
|---|---|
| NULL | A09, A20, B05, B16, C13, C17, C23, C29, S01, S14, S16 |
| Rỗng | A10, B19, C18, C24 |
| Chỉ khoảng trắng (space, tab, CR, LF, VT, NBSP) | A11, A12, A26, A27, B17, C19, C25, C39, C40, C41, C46, C47, R04–R08 |
| Sai định dạng | A13–A17, A24, A28, A29, B18, C20, C21, C26, C42–C45, C48, C49, S03, S05, S06, S12, S13 |
| Giá trị âm / bằng 0 | B03, B04, C11, C12, S02, S08, S09, S15, S18 |
| Vượt giới hạn | A18, A19, A25, B09, B12, C15, C22, C27, C28 |
| Có phần lẻ | B06, B07, B08, C14 |
| Không tồn tại | A06–A08, B13–B15, C08–C10, S07, S10, D8 |
| Trùng | C35–C37, S04, S11, D2 |
| Vượt hạn mức ("số dư không đủ"), biên | B01, B02, B10, C02, C03, C05 |
| Rollback, lỗi SQL giữa transaction | E01–E04, C16, C28, C30, C31, C38 |
| Idempotency | C32–C34, D3 |
| Deadlock / lock wait timeout | D7 / D6 |
| Đồng thời, dữ liệu bị đổi đồng thời | D1–D5, D8 |

### Dữ liệu mẫu

| HMGD | Hạn mức | Thời hạn | Dùng cho |
|---|---|---|---|
| 1 | 100.000.000 | 2026-12-31 | A, B, C |
| 2 | 100.000.000 | 2099-12-31 | D, E |
| 3 | 100.000.000 | 2026-01-01 (đã hết hạn) | D5 |

| CIF | TGD ban đầu | HMGD | Dùng cho |
|---|---|---|---|
| CIF001 | 80.000.000 | 1 | A, B, C |
| CIF002 | 0 (mặc định) | 1 | C |
| CIF003 | 0 | chưa gán | A, B, C |
| CIF004, CIF005 | 0 | 2 | D (thủ công) |
| CIF006 | 0 | 2 | E |
| CIF008 | 0 | 2 | D8 (bị xóa giữa chừng) |
| CIF007 | 0 | 999 (không tồn tại, tạo khi tắt khóa ngoại) | A, B, C |

### Kỳ vọng sau khi chạy phần tự động (chưa xác nhận bằng thực thi)

- Mọi dòng trong `test_ket_qua` có `danh_gia = 'OK'`.
- Bảng `lenh` có đúng `E-001, L001, L002, L006, L007`.
- TGD: CIF001 = 100.000.000, CIF002 = 50.001.000, CIF006 = 1.000.000, các khách còn lại = 0.

Một số mã lỗi chuyển đổi kiểu có thể khác giữa các bản MySQL; với những test này, cột `ky_vong` liệt kê nhiều đáp án, ngăn bằng `|`.

## Giới hạn còn tồn tại

1. **Chưa chạy trên MySQL.** Cú pháp và hành vi (đặc biệt: mã lỗi chuyển đổi tham số, `REGEXP_LIKE` trong `CHECK`, `[[:space:]]` có gồm VT/NBSP không, làm tròn mili giây, hành vi `$` của ICU) cần được xác nhận bằng cách chạy `03_test.sql`.
2. Không phát hiện được caller đã `START TRANSACTION` thủ công với `autocommit = 1`.
3. Phần lẻ dài hơn 30 chữ số của giá trị giao dịch bị làm tròn trước khi procedure kiểm tra.
4. **`KILL QUERY`, client timeout hoặc mất kết nối giữa transaction:** khi kết nối bị đóng, server tự ROLLBACK. Nhưng nếu chỉ câu lệnh bị ngắt mà kết nối vẫn còn (ví dụ `KILL QUERY`), handler của procedure có thể không chạy, và **transaction có thể vẫn mở** trên kết nối đó. Backend nên gọi `ROLLBACK` sau **mọi** exception từ `sp_dat_lenh` trước khi trả kết nối về pool. `ROLLBACK` khi không có transaction là vô hại.
5. Deadlock chỉ được tái hiện bằng một luồng khóa sai thứ tự (D7); giữa các lệnh đặt với nhau, thứ tự khóa thống nhất giúp tránh deadlock theo thiết kế, nhưng chưa được kiểm chứng bằng tải lớn.
6. Quyền: script chưa tạo user ứng dụng. Nếu ứng dụng có quyền `UPDATE` trực tiếp trên `khach_hang`, quy tắc TGD có thể bị vượt qua.
7. Dữ liệu test CIF007 cố ý vi phạm khóa ngoại. Chạy lại `03_test.sql` hoặc `01_schema.sql` sẽ xóa dữ liệu này.
8. Bảng `test_ket_qua` và các procedure `t_*` nằm trong cùng database `hmgd_db`. Trigger giả lập lỗi được xóa ở cuối `03_test.sql`; nếu file dừng giữa chừng, chạy lại file (hoặc `01_schema.sql`) để dọn.
