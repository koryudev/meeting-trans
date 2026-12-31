# Meeting Trans

[Xem clip giới thiệu 14 giây](docs/demo.mp4) · [Tải Windows x64](https://github.com/koryudev/meeting-trans/releases/download/v0.3.0/Meeting-Trans-0.3.0-Windows-x64.zip) · [Hướng dẫn Windows](Windows/README.md) · [English](README.md)

Clip minh họa một cuộc họp bằng giọng tổng hợp. Chữ và bản dịch được ghi lại từ ứng dụng.

Meeting Trans là ứng dụng macOS chép lời họp Teams Web, Teams Desktop và họp trực tiếp. TinyASR và TinyLID xử lý tiếng Nhật, Anh và Việt trên máy. Mặc định HY-MT1.5-1.8B dịch ngay trên máy. Bạn có thể đổi sang Google Translate Free, Google Cloud hoặc chọn **Tắt dịch** để chỉ chép lời trên máy.

Giao diện chính dùng bố cục A xếp dọc, với lịch sử ở thanh bên và bản dịch nổi bật dưới nguyên văn. Cửa sổ nổi có hai kiểu, thanh phụ đề và khung hội thoại. Xem [mockup cửa sổ chính](docs/mockups/meeting-layout.html), [mockup cửa sổ nổi](docs/mockups/floating-window.html) và [đặc tả thiết kế](docs/superpowers/specs/2026-12-31-meeting-trans-design.md).

## Cài đặt và mở ứng dụng

[Tải bản Mac](https://github.com/koryudev/meeting-trans/releases/latest) cho Apple Silicon chạy macOS 15 trở lên. Mở DMG và kéo Meeting Trans vào Applications. Bản này ký ad-hoc, chưa được Apple công chứng. Chọn **Tải HY-MT** để tải một lần 1,13 GB từ Tencent qua Hugging Face hoặc **Chỉ chép lời** để dùng TinyASR ngay. Xem [điều khoản mô hình](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/main/License.txt) trước khi tải. Dự án độc lập, không liên kết với Tencent.

### Tự dựng trên Mac
 Nếu đã có bản dựng, mở `build/Meeting Trans.app` từ Finder. Để tự dựng, cài Xcode Command Line Tools rồi chạy các lệnh sau trong thư mục gốc của repo.

```sh
./Scripts/build.sh
open "build/Meeting Trans.app"
```

Khi thiếu thư viện hoặc model trong `build/tinyasr/`, script cần Python 3, Cargo và mạng để chuẩn bị mã nguồn và các model đã ghim phiên bản. Bundle đóng gói model Nhật, Anh, Việt, TinyLID và VAD. Script cũng tải [HY-MT1.5-1.8B Q4_K_M của Tencent](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF) (1,13 GB) và [llama.cpp b13844](https://github.com/ggml-org/llama.cpp/releases/tag/b13844), kiểm tra SHA-256 và đóng gói cùng giấy phép trong Contents/Resources/HYMT. Sau khi dựng, chép lời, dịch bằng HY-MT và phát lại hoạt động ngoại tuyến. Dịch văn bản qua Google cần mạng.

## Bắt đầu một cuộc họp

1. Chọn **Cuộc họp mới** rồi chọn **Nguồn âm thanh** ở thanh bên.

   | Chế độ | Nguồn thu |
   | --- | --- |
   | **Teams Web** | Âm thanh của trình duyệt đã chọn và micro mặc định. Mở Teams trong Brave hoặc một trình duyệt có trong bộ chọn, bấm **Làm mới** rồi chọn đúng tiến trình. Mọi tab phát tiếng trong trình duyệt đó đều có thể được ghi. |
   | **Teams Desktop** | Âm thanh của ứng dụng Teams đang chạy và micro mặc định. Mở Teams, bấm **Làm mới** rồi kiểm tra đúng ứng dụng trong bộ chọn. |
   | **Họp trực tiếp** | Micro mặc định của macOS. Ứng dụng tự nhận diện cả ba tiếng. |

2. Cho phép **Micro** trong **Cài đặt hệ thống → Quyền riêng tư & Bảo mật**. Với Teams Web và Teams Desktop, cấp thêm quyền **Ghi màn hình và âm thanh hệ thống** nếu macOS yêu cầu. Menu **Cài đặt quyền** mở các mục tương ứng. Luồng họp online dùng Core Audio để thu âm thanh của ứng dụng đã chọn.
3. Bấm **Thử mức âm**, phát âm thanh được phép trong Teams hoặc trình duyệt và nói vào micro. Kiểm tra tên thiết bị và tín hiệu từng nguồn. Dùng tai nghe khi họp online để micro ít thu lặp tiếng loa. Bấm **Kết thúc thử** khi xong hoặc **Bắt đầu** để chuyển sang ghi và chép lời. Lúc ghi, thanh mức âm chỉ chuyển động khi app phát hiện giọng nói. Lượt thử mức âm chạy trong bộ nhớ.
4. Bấm **Bắt đầu**. Chấm đỏ và đồng hồ ở cửa sổ chính xuất hiện khi nguồn thu, kho lưu và bản ghi đã sẵn sàng. **Tạm dừng** chốt phần đã thu và giữ nguyên đồng hồ. **Tiếp tục** nối phần mới vào cùng phiên. Nếu máy ngủ, tiếp tục thủ công sau khi máy thức.
5. Bấm **Dừng** để chốt lời thoại và âm thanh trên máy. Việc lưu cục bộ có thể hoàn tất trong khi bản dịch còn chờ. Khi thoát ứng dụng giữa phiên, chọn **Dừng, lưu và thoát** hoặc **Quay lại cuộc họp**.

### Theo dõi lời thoại

- **Lọc mic** mặc định bật. App giảm tiếng ù và tiếng nền đều của micro trước khi lưu AAC và chép lời. Nút cạnh đồng hồ mức âm cho phép bật hoặc tắt ngay trong phiên. Menu bộ dịch và menu dấu ba chấm trên cửa sổ nổi cũng có **Khử nhiễu mic**. Tiếng ứng dụng, lượt thử mức âm và các bản ghi cũ không qua bộ lọc.
- **Auto → EN + VI** hiển thị cả tiếng Anh và tiếng Việt. Bấm vào cụm ngôn ngữ để đổi tiếng gốc và chọn một hoặc nhiều tiếng trong mục **Hiển thị**. Nút bên cạnh cho biết bộ dịch đang dùng. Nếu người nói dùng một trong các tiếng đã chọn, app giữ nguyên dòng đó và chỉ dịch phần còn lại. Với một đích, nguyên văn tạm hiện cho đến khi dịch xong. Lịch sử vẫn giữ nguyên văn.
- Khi họp trực tuyến, bấm **Tạm dừng** để chọn lại ứng dụng trong cùng chế độ, rồi **Tiếp tục**. Bấm **Mở nổi** để ẩn cửa sổ chính. Đóng cửa sổ nổi hoặc bấm mũi tên để quay lại mà không kết thúc phiên.

- Nguyên văn có thể xuất hiện khi người nói còn đang nói. Khi bật dịch, bản dịch tạm có thể cập nhật theo nguyên văn và được thay bằng kết quả cuối. Lịch sử lưu các lượt đã chốt.
- **Tự động cuộn** bật mặc định khi họp và theo dõi cả câu dịch đang dài ra. Nếu bản dịch dài hơn khung, app cuộn từng phần cách nhau 2 giây, giữ lại khoảng 28% chiều cao khung để đọc nối tiếp. Khi câu gốc nối dài, phần đã dịch vẫn hiển thị tạm trong lúc chờ bản mới. Cuộn lên để đọc lại, bấm mũi tên **Trở về trực tiếp** để tiếp tục. Có thể đổi chế độ trong menu dịch ở cửa sổ chính hoặc menu dấu ba chấm ở cửa sổ nổi. Chọn **Mở nổi** khi đang họp để hiển thị phụ đề cạnh Teams. Dùng **Khung** hoặc **Thanh** để đổi kiểu trong cùng phiên.
- Kéo cửa sổ nổi bằng tay nắm. Dùng **A− / A+** để chỉnh chữ và menu để ẩn nguyên văn, chỉnh độ đục, đổi đích dịch hoặc điều khiển phiên. Nút mũi tên mở lại cửa sổ chính. Có thể mở lại từng cửa sổ từ menu **Cửa sổ**. Đóng hoặc ẩn cửa sổ giữa phiên vẫn tiếp tục thu.

## Dịch văn bản và chuẩn bị câu trả lời

Ở màn hình **Cuộc họp mới**, bấm **Dịch thử** để dịch câu “Can we start the meeting?” sang tiếng Việt. Thao tác này chỉ dịch câu mẫu và không mở micro. Nếu đang xem lịch sử, mở menu dịch và chọn **Dịch thử một câu**.

Menu dịch ghi nhớ lựa chọn cho lần mở sau.

- **HY-MT1.5-1.8B** là mặc định khi chưa có lựa chọn. Model chạy trên máy, không cần khóa API. Lần dịch đầu có thể mất thêm vài giây để nạp model. Khi dịch lỗi, app không tự chuyển sang Google. Hãy kiểm tra lại tên riêng, con số và thời hạn trong nguyên văn.
- **Google Translate Free** dùng giao diện web không chính thức qua thư viện libcurl của macOS, không yêu cầu API key hoặc cài thêm Python. Google có thể thay đổi giao diện hoặc giới hạn tần suất. Nếu gặp HTTP 429, hãy chờ rồi bấm **Thử dịch lại** cho phần chưa dịch. App không tự đổi sang Cloud.
- **Tắt dịch** ngừng gửi văn bản mới. Chép lời, lưu và nghe lại vẫn hoạt động trên máy.
- **Google Cloud** dùng Cloud Translation Basic v2 và có thể phát sinh phí. Bật Cloud Translation API và thanh toán trong dự án Google Cloud. Tạo tệp JSON riêng như dưới đây rồi chọn **Google Cloud** và **Chọn cấu hình Google…**. App lưu đường dẫn đến tệp. Đừng chia sẻ tệp khóa.

```json
{"apiKey":"API_KEY_CUA_BAN"}
```

- **Ngôn ngữ gốc** mặc định tự nhận Nhật, Anh và Việt. Khi họp online, khóa ngôn ngữ chỉ áp dụng cho tiếng ứng dụng. Micro vẫn tự nhận cả ba tiếng.
- Khi chọn **Tự động theo lượt trả lời**, lời Nhật và Anh được dịch sang Việt. Với lời Việt, **Dịch lời tôi sang → Tự động** dùng lượt Nhật hoặc Anh đã chốt, đủ tin cậy và gần nhất trước lượt Việt. Khi họp online, ngữ cảnh lấy từ tiếng ứng dụng. Khi họp trực tiếp, ngữ cảnh lấy từ micro. Nếu nói tiếng Việt trước, chọn **Tiếng Nhật** hoặc **Tiếng Anh** khi app hỏi. Lựa chọn tạm dùng đến khi có ngữ cảnh đối phương. Bạn cũng có thể khóa đích Nhật hoặc Anh từ menu cho các lượt Việt tiếp theo.
- **Nói nháp qua micro.** Khi họp online, tắt mic trong Teams, kiểm tra mức micro trong Meeting Trans rồi nói tiếng Việt. Meeting Trans vẫn thu từ thiết bị và lưu lời nháp nói như một lượt thoại. Khi sẵn sàng trả lời, bật lại mic trong Teams.
- **Gõ câu nháp.** Trong phiên đang ghi hoặc đã tạm dừng, mở **Soạn câu trả lời**, gõ tiếng Việt và bấm **Dịch** hoặc **Enter**. **Shift+Enter** xuống dòng, **Esc** thu gọn và Enter xác nhận chữ trước nếu bộ gõ đang ghép chữ. App dùng đích bạn đã khóa hoặc lượt đối phương đã chốt gần nhất. Nếu chưa có đích, app hỏi Nhật hoặc Anh trước khi gửi. Bản nháp dùng chung giữa cửa sổ chính và cả hai kiểu cửa sổ nổi. Dùng **Sao chép** để tự dán bản dịch hoặc **Xóa** để bỏ nháp và kết quả.

## Lịch sử, phát lại và dữ liệu

Chọn phiên trong **Lịch sử** để đọc nguyên văn và bản dịch theo nguồn và mốc thời gian. Khi đã kết thúc thu, bấm ▶ ở một câu để nghe đúng nguồn trong khoảng thời gian của câu đó. Dùng **Phát cả cuộc họp** và thanh thời gian để nghe hai nguồn trên cùng trục thời gian. Thời gian tạm dừng được loại khỏi trục này. Mục **Khoảng thiếu âm thanh** liệt kê đoạn thiếu theo nguồn. Lịch sử vẫn đọc được khi phiên chỉ có văn bản hoặc tệp âm thanh bị thiếu.

Với lượt có ngôn ngữ chưa chắc chắn và bản ghi phù hợp, dùng **Chép lại theo ngôn ngữ** để chọn Nhật, Anh hoặc Việt. Dùng **Chép bù** khi app báo có khoảng chờ xử lý và âm thanh còn đọc được. Nếu cần xóa phiên đã kết thúc, chọn **Xóa cuộc họp…** và xác nhận. Thao tác xóa cả âm thanh, lời thoại và bản dịch của phiên đó.

Dữ liệu mặc định nằm trong `~/Library/Application Support/Meeting Trans/`. Lịch sử mới dùng `history.sqlite`, âm thanh AAC mono nằm trong `Audio/` dưới dạng các tệp M4A theo phiên và theo nguồn. App nhập lịch sử JSON cũ từ `Meetings/` theo ID phiên để tránh trùng. Phiên bị đóng đột ngột có thể xuất hiện dưới trạng thái **Bị gián đoạn**, với dữ liệu đọc được đã phục hồi và các khoảng thiếu nếu có.

### Quyền riêng tư và chi phí

- Âm thanh và lịch sử được giữ trên máy cho đến khi xóa. Xin sự đồng ý của người tham gia trước khi ghi. Hãy lưu ý cả lời nói nháp qua micro và âm thanh từ các tab khác của trình duyệt đã chọn.
- Khi bật Google, app gửi văn bản cần dịch, gồm câu tạm, câu cuối và bản nháp bạn chủ động bấm **Dịch**, kèm cặp ngôn ngữ. Audio được xử lý và lưu cục bộ. Bản nháp gõ và kết quả chỉ nằm trong bộ nhớ của phiên. **Sao chép** đưa bản dịch vào clipboard. Giữ tệp API key ở nơi riêng tư.
- Chế độ Google Cloud có thể phát sinh phí trên dự án Google Cloud của bạn. Lượng ký tự gửi phụ thuộc vào lời thoại, số lần cập nhật bản tạm, thao tác dịch nháp và thử lại. Với AAC khoảng 64 kbps, dự trù khoảng **29 MB/giờ mỗi nguồn** hoặc **58 MB/giờ cho hai nguồn**, trước phần phụ trội của tệp và cơ sở dữ liệu.

## Xử lý sự cố

| Dấu hiệu | Cách xử lý |
| --- | --- |
| Thiếu quyền hoặc micro im lặng | Mở **Cài đặt quyền**, bật quyền tương ứng, mở lại app nếu macOS yêu cầu. Kiểm tra thiết bị mặc định trong **Cài đặt hệ thống → Âm thanh → Đầu vào**, rồi **Thử mức âm**. |
| Không thấy Teams hoặc trình duyệt, hoặc nguồn mất giữa phiên | Mở ứng dụng cần thu, cho phát âm thanh, rồi **Làm mới** và chọn đúng tiến trình. Khi đang thu, dùng **Chọn lại tiến trình** nếu app yêu cầu. Trong thời gian mất tiếng ứng dụng, micro có thể tiếp tục ghi và khoảng thiếu được đánh dấu theo nguồn. |
| Sai tiếng gốc hoặc bản dịch thiếu | Kiểm tra tiếng gốc, đích dịch và bộ dịch đang chọn. Dùng **Chép lại theo ngôn ngữ** nếu câu có âm thanh đủ để xử lý lại. |
| Dịch báo mất mạng, lỗi cấu hình hoặc quá hạn mức | Kiểm tra kết nối và chờ nếu bị giới hạn. Riêng Google Cloud, kiểm tra tệp JSON, API key, hạn mức và thanh toán. Sau khi khắc phục, bật Google rồi bấm **Thử dịch lại** cho lời thoại đã lưu, hoặc bấm **Dịch** lại trong ô soạn. Các câu đã chốt dùng đích đã lưu khi thử lại. |
| Lịch sử mở được nhưng nút nghe lại bị khóa | Bấm **Dừng** nếu phiên hiện tại đang ghi hoặc đang tạm dừng. Phiên JSON cũ có thể chỉ có chữ. Với phiên có bản ghi, xem mục **Khoảng thiếu âm thanh** và thông báo tệp thiếu hoặc hỏng. |
| App báo chưa lưu đầy đủ hoặc ổ đĩa đầy | Giải phóng dung lượng rồi bấm **Thử lưu lại** nếu nút xuất hiện. Chờ lưu xong trước khi thoát. Kiểm tra phiên trong lịch sử và xem cảnh báo về phần thiếu. |

## Kiểm tra và giới hạn

Chạy từ thư mục gốc sau khi đã chuẩn bị bản dựng và bộ TinyASR.

| Lệnh | Phạm vi |
| --- | --- |
| `codesign --verify --strict "build/Meeting Trans.app"` | Kiểm tra chữ ký của bundle cục bộ. |
| `./Scripts/check-launch.swift` | Mở và thoát bản đóng gói với kho trống riêng, không bắt đầu ghi âm. |
| `./Scripts/check-archive-endurance.sh` | Ghi và đọc lại hai nguồn âm thanh mẫu dài 60 phút ở tốc độ tăng tốc. |
| `./Scripts/check-hymt.sh` | Dịch năm câu mẫu theo bốn chiều bằng model trong app, kiểm tra lỗi thiếu model. |
| `./Scripts/check-mvp.sh` | Mẫu Nhật, Anh, Việt, dịch qua API giả lập, lưu và mở lại SQLite, phát lại và phục hồi trên kho thử riêng. Nếu thiếu WAV, script tạo mẫu bằng giọng macOS. |
| `./Scripts/check-mac-live.sh` | Kiểm tra lọc mic, TinyASR, HY-MT và hai kiểu cửa sổ nổi bằng mẫu cục bộ. Chạy sau khi build và tạo mẫu qua check-mvp. |
| `./Scripts/check-transcript-scroll.sh` | Kiểm tra cuộn và giữ vị trí đang đọc trong cửa sổ kiểm thử. Cần phiên macOS có giao diện đồ họa. |
| `./Scripts/check-r1-speech.sh --self-test` | Tự kiểm cách tính chỉ số nhận dạng và độ trễ. |
| `./Scripts/check-r1-speech.sh` | Đo nhận dạng và độ trễ nguyên văn trên giọng tổng hợp Kyoko, Samantha và Linh. Xem đường dẫn kết quả ở dòng `R1 evidence directory`. Mã thoát 2 báo có tiếng dưới ngưỡng 19/20 trên mẫu sạch, với kết quả đã được ghi. |


Bản dịch tạm có thể thay đổi và độ trễ phụ thuộc vào tiếng nói, nguồn thu và mạng. Đổi ngôn ngữ giữa câu, tiếng ồn và nhiều người nói vào cùng một micro có thể làm sai lời chép hoặc ngôn ngữ. Nhãn nguồn chỉ cho biết âm thanh đến từ ứng dụng hay micro. Mỗi lần chỉ thu một phiên. Việc gửi tin nhắn và phát lời trả lời vào cuộc gọi do người dùng thực hiện trong Teams. Phạm vi hiện tại chưa có nhận diện người nói, tóm tắt, đồng bộ đám mây hoặc ghi âm sau khi thoát.

Nghiệm thu trên bản tích hợp còn cần cuộc gọi Teams Web và Desktop thật, micro phòng, đổi thiết bị, Google Cloud thật, cửa sổ nổi khi Teams toàn màn hình hoặc chuyển Spaces, bộ gõ tiếng Việt và phép đo độ trễ, độ lệch phát lại trong phiên dài.
