# Meeting Trans · Windows x64

Dùng Windows 10 hoặc 11 trên máy Intel hoặc AMD 64-bit. Tải **Meeting-Trans-0.3.0-Windows-x64.zip** từ [GitHub Releases](https://github.com/koryudev/meeting-trans/releases/tag/v0.3.0). Giải nén toàn bộ rồi mở **MeetingTrans.exe**. Giữ nguyên thư mục runtime và các DLL đi kèm. Bản thử nghiệm chưa ký số.

1. Xem [điều khoản HY-MT](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/265b2e615a7dc9b06c435dc878829ad99a512ba2/License.txt) trước khi tải. Thử dịch câu mẫu để tải mô hình khi có mạng. TinyASR, TinyLID và HY-MT1.5-1.8B chạy trên máy sau khi tải. Ứng dụng kiểm tra SHA-256 và lưu mô hình trong `%LOCALAPPDATA%\MeetingTrans\Models`.
2. Chọn micro, tiếng máy tính hoặc cả hai. Nguồn máy tính thu toàn bộ đầu ra mặc định của Windows, kể cả thông báo. Nên dùng tai nghe và xin phép trước khi ghi.
3. **Lọc mic** mặc định bật. Bộ lọc giảm tiếng ù và nền đều trước khi ghi WAV và chép lời từ mic. Tiếng máy tính và các bản ghi cũ được giữ nguyên. Nếu giọng nhỏ bị mờ, có thể tắt ngay trong khi ghi. Bộ lọc không tách giọng người nói khác.
4. Dùng **Auto → EN + VI** để đọc cả tiếng Anh và tiếng Việt. Bấm nút ngôn ngữ để đổi tiếng gốc và tích hoặc bỏ từng đích. Lời trùng đích dùng nguyên văn. Đổi đích áp dụng cho lượt tiếp theo. Bấm Tạm dừng để đổi nguồn âm thanh rồi Tiếp tục.
5. Mở nổi sẽ ẩn cửa sổ chính. Bấm Mở chính hoặc đóng cửa sổ nổi để quay lại.
6. Dừng để lưu. Mở lịch sử để nghe lại hoặc xuất văn bản. Tệp WAV theo nguồn và transcript JSON nằm trong `%LOCALAPPDATA%\MeetingTrans\Meetings`. Mỗi nguồn dùng khoảng 115 MB/giờ.

Bản Windows hiện dùng dịch cục bộ, chưa có lựa chọn Google hoặc thu riêng một ứng dụng như bản Mac. Nếu không thu được, kiểm tra quyền micro cho ứng dụng desktop và thiết bị mặc định của Windows. Dùng đầu vào từ 16 kHz trở lên.

## Tự dựng

Cần PowerShell 7.4+, Git, .NET 10 SDK, Rust stable MSVC x64 và Visual Studio C++ Build Tools. Chạy `pwsh -File Windows/build.ps1` từ gốc repo. Dùng thư mục dist mới cho mỗi lần dựng. Script kiểm tra khởi động, DLL TinyASR, chuyển đổi tần số và bộ lọc bằng tín hiệu tổng hợp.

Thư viện [NAudio](https://github.com/naudio/NAudio), [TinyASR](https://github.com/dkaraush/tinyasr) và [llama.cpp](https://github.com/ggml-org/llama.cpp) có giấy phép kèm gói. Xem điều khoản mô hình tại [Telegram TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) và [Tencent HY-MT](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF).
