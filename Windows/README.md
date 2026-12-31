# Meeting Trans · Windows x64

Dùng Windows 10 hoặc 11 trên máy Intel hoặc AMD 64-bit. **[Tải bản Windows v0.4.2 · ZIP · 91 MiB](https://github.com/koryudev/meeting-trans/releases/download/v0.4.2/Meeting-Trans-0.4.2-Windows-x64.zip)**. Giải nén toàn bộ vào thư mục mới rồi mở **MeetingTrans.exe**. Giữ nguyên thư mục runtime và các DLL đi kèm. Bản thử nghiệm chưa ký số.

Bản v0.4.2 tách toàn bộ model khỏi ZIP. Nếu dùng tiếng Việt, bạn có thể tải thêm [BKAI Gipformer INT8](https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs) cho [bộ nhận dạng Rust](https://github.com/bkai-research/bkai-gipformer-rs) dựa trên GipFormer 1.5 của G-Group AI Lab. Giấy phép CC BY-NC 4.0 chỉ cho phép sử dụng phi thương mại. Xem chi tiết trong `Gipformer/NOTICE`. Khi đã cài, ứng dụng ưu tiên Gipformer để chốt lời tiếng Việt. Nếu model chậm, lỗi hoặc trả về rỗng, ứng dụng dùng kết quả TinyASR.

1. Mở **Tải ngôn ngữ**, tìm theo tên hoặc mã và bấm **Tải** cạnh từng tiếng cần dùng. Có 34 tiếng. Khi nhiều tiếng dùng chung một gói, bấm **Bật** để dùng thêm tiếng khác mà không phải tải lại. Bấm **Đang bật** để tắt một tiếng và giữ tệp trên máy. Bấm **Xong** rồi **Bắt đầu**. Mở app, bấm ghi và chọn tiếng đích đều không tự tải model. Muốn dịch ngoại tuyến, bấm **↓ Tải HY-MT**. Xem [điều khoản HY-MT](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/265b2e615a7dc9b06c435dc878829ad99a512ba2/License.txt) trước khi tải. TinyASR, TinyLID và HY-MT1.5-1.8B chạy trên máy sau khi tải. Ứng dụng kiểm tra SHA-256 và lưu mô hình trong `%LOCALAPPDATA%\MeetingTrans\Models`.
2. Chọn micro, tiếng máy tính hoặc cả hai. Nguồn máy tính thu toàn bộ đầu ra mặc định của Windows, kể cả thông báo. Nên dùng tai nghe và xin phép trước khi ghi.
3. **Lọc mic** mặc định bật. Bộ lọc giảm tiếng ù và nền đều trước khi ghi WAV và chép lời từ mic. Tiếng máy tính và các bản ghi cũ được giữ nguyên. Nếu giọng nhỏ bị mờ, có thể tắt ngay trong khi ghi. Bộ lọc không tách giọng người nói khác.
4. Bấm nút ngôn ngữ để chọn tiếng đã bật cho từng nguồn và chọn ngôn ngữ đích. Auto chỉ xét các tiếng bạn đã bật. Nếu chỉ bật một tiếng, app dùng thẳng tiếng đó. Khi thu cả hai, nhãn bên trái dấu / là tiếng máy, bên phải là tiếng micro. Bỏ chọn **Thu micro** hoặc **Thu tiếng máy** để ngừng ghi và chép lời nguồn đó ngay trong phiên. Lời trùng đích dùng nguyên văn. Đổi đích áp dụng cho lượt tiếp theo. Bấm Tạm dừng để đổi nguồn âm thanh rồi Tiếp tục.
5. Mở nổi sẽ ẩn cửa sổ chính. Bấm Mở chính hoặc đóng cửa sổ nổi để quay lại.
6. Bấm **Xuất TXT** khi đang ghi để lưu các dòng đã chốt. Dừng để lưu toàn bộ cuộc họp rồi mở lịch sử để nghe lại hoặc xuất văn bản. Tệp WAV theo nguồn và transcript JSON nằm trong `%LOCALAPPDATA%\MeetingTrans\Meetings`. Mỗi nguồn dùng khoảng 115 MB/giờ.

Bản Windows hiện dùng dịch cục bộ, chưa có lựa chọn Google hoặc thu riêng một ứng dụng như bản Mac. Nếu không thu được, kiểm tra quyền micro cho ứng dụng desktop và thiết bị mặc định của Windows. Dùng đầu vào từ 16 kHz trở lên.

## Tự dựng

Cần PowerShell 7.4+, Git, .NET 10 SDK, Rust stable MSVC x64 và Visual Studio C++ Build Tools. Chạy `pwsh -File Windows/build.ps1` từ gốc repo. Dùng thư mục dist mới cho mỗi lần dựng. Script kiểm tra khởi động, DLL TinyASR, Gipformer, ngắt câu, chuyển đổi tần số và bộ lọc bằng tín hiệu tổng hợp.

Thư viện [NAudio](https://github.com/naudio/NAudio), [TinyASR](https://github.com/dkaraush/tinyasr) và [llama.cpp](https://github.com/ggml-org/llama.cpp) có giấy phép kèm gói. Xem điều khoản mô hình tại [Telegram TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) và [Tencent HY-MT](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF).
