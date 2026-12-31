# Meeting Trans

Chép lời cuộc họp trực tiếp với 34 ngôn ngữ trên macOS và Windows. Tải các ngôn ngữ bạn cần để chép lời ngoại tuyến.

## Tải bản cài đặt v0.4.2

| Máy của bạn | Tải trực tiếp | Cách cài |
| --- | --- | --- |
| Mac dùng chip Apple Silicon, macOS 15 trở lên | **[Tải DMG · 30 MiB](https://github.com/koryudev/meeting-trans/releases/download/v0.4.2/Meeting-Trans-0.4.2-macOS-arm64.dmg)** | Mở DMG, kéo **Meeting Trans** vào **Applications** rồi mở ứng dụng từ đó. |
| Windows 10 hoặc 11, Intel/AMD 64-bit | **[Tải ZIP · 91 MiB](https://github.com/koryudev/meeting-trans/releases/download/v0.4.2/Meeting-Trans-0.4.2-Windows-x64.zip)** | Giải nén toàn bộ vào thư mục mới rồi mở `MeetingTrans.exe`. Giữ các tệp đi kèm trong cùng thư mục. |

**Lần đầu sử dụng**, mở **Tải ngôn ngữ** và tải từng tiếng cần chép lời trước khi bấm **Bắt đầu**. Gói cài chưa bao gồm mô hình giọng nói. Nếu muốn dịch ngoại tuyến, tải thêm **HY-MT** (1,13 GB).

**Khi cập nhật**, dừng và lưu cuộc họp, thoát hẳn ứng dụng rồi cài bản mới và mở lại. Trên Mac, chọn **Thay thế** nếu được hỏi. Nếu nâng cấp từ v0.4.0, trên Mac bạn cần tải lại các ngôn ngữ một lần. Windows dùng lại các gói TinyASR đã cài.

Bản Mac được ký ad-hoc và chưa được Apple công chứng. Bản Windows chưa ký số, có sẵn .NET và dùng giao diện tiếng Việt.

[Thông tin phát hành](https://github.com/koryudev/meeting-trans/releases/tag/v0.4.2) · [Hướng dẫn Windows](Windows/README.md) · [Xem demo 14 giây](docs/demo.mp4) · [English](README.md)

Video minh họa dùng giọng tổng hợp. Chữ và bản dịch được ghi lại từ ứng dụng.

## Bắt đầu trên Mac

Meeting Trans chép lời từ ứng dụng, âm thanh hệ thống hoặc micro. TinyASR và TinyLID xử lý giọng nói trên máy. Khi có sẵn HY-MT1.5-1.8B, app mặc định dịch trên máy. Bạn có thể đổi sang Google Translate Free hoặc chọn **Tắt dịch** để chỉ chép lời.

Mở **Cuộc họp mới → Tải ngôn ngữ**. Tìm theo tên hoặc mã rồi bấm **Tải** cạnh từng tiếng bạn cần. Dung lượng đã tính các tệp dùng chung còn thiếu. Ví dụ, tải tiếng Việt lần đầu cần khoảng 42,6 MB. Khi một tiếng dùng chung gói đã có, bấm **Bật** để dùng ngay. Bấm **Đang bật** để tắt một tiếng và giữ tệp trên máy. Chọn **Xong** để quay lại cuộc họp.

**Auto** chỉ xét những tiếng bạn đã bật. Khi chỉ có một tiếng, app dùng thẳng tiếng đó. Mở app, bấm ghi và chọn ngôn ngữ đích đều không tự tải model. Để dịch ngoại tuyến, mở bộ chọn dịch, rê chuột lên biểu tượng tải để xem thông tin rồi bấm **Tải HY-MT**. App tải một lần 1,13 GB từ Tencent qua Hugging Face. Xem [điều khoản mô hình](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/main/License.txt) trước khi tải. Dự án độc lập, không liên kết với Tencent.

Bật tiếng Việt để thấy tùy chọn tải [model BKAI Gipformer INT8](https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs) trên macOS và Windows. Model và [bộ nhận dạng Rust](https://github.com/bkai-research/bkai-gipformer-rs) dùng giấy phép CC BY-NC 4.0, chỉ dành cho nghiên cứu và mục đích phi thương mại. Model dựa trên GipFormer 1.5 của G-Group AI Lab. Xem thông tin tác giả trong `Contents/Resources/Gipformer/NOTICE`. Để dựng bản không kèm Gipformer, đặt `MEETING_GIPFORMER=0` và chọn đường dẫn `MEETING_APP_PATH` mới.

## Bắt đầu một cuộc họp

1. Chọn **Cuộc họp mới** rồi chọn **Nguồn âm thanh** ở thanh bên.

   | Chế độ | Nguồn thu |
   | --- | --- |
   | **Ứng dụng + micro** | Chọn thẳng tên ứng dụng trong menu **Nguồn âm thanh**. Danh sách tự cập nhật khi ứng dụng mở hoặc đóng. Với trình duyệt, mọi tab phát tiếng trong cùng trình duyệt có thể được ghi. Nếu ứng dụng đóng, app không tự chuyển sang thu toàn hệ thống. |
   | **Toàn hệ thống + micro** | Thu mọi âm thanh phát trên máy, gồm thông báo và ứng dụng khác. Tiếng máy và micro được lưu riêng. |
   | **Chỉ micro** | Chỉ thu micro mặc định của macOS. |

2. Cho phép **Micro** trong **Cài đặt hệ thống → Quyền riêng tư & Bảo mật**. Với chế độ Ứng dụng và Toàn hệ thống, cấp thêm quyền **Ghi màn hình và âm thanh hệ thống** nếu macOS yêu cầu. Menu **Cài đặt quyền** mở các mục tương ứng. App dùng Core Audio để thu theo nguồn đã chọn.
3. Bấm **Thử mức âm**, phát âm thanh được phép trong Teams hoặc trình duyệt và nói vào micro. Kiểm tra tên thiết bị và tín hiệu từng nguồn. Dùng tai nghe khi họp online để micro ít thu lặp tiếng loa. Bấm **Kết thúc thử** khi xong hoặc **Bắt đầu** để chuyển sang ghi và chép lời. Lúc ghi, thanh mức âm chỉ chuyển động khi app phát hiện giọng nói. Lượt thử mức âm chạy trong bộ nhớ.
4. Bấm **Bắt đầu**. Chấm đỏ và đồng hồ ở cửa sổ chính xuất hiện khi nguồn thu, kho lưu và bản ghi đã sẵn sàng. **Tạm dừng** chốt phần đã thu và giữ nguyên đồng hồ. **Tiếp tục** nối phần mới vào cùng phiên. Nếu máy ngủ, tiếp tục thủ công sau khi máy thức.
5. Bấm **Dừng** để chốt lời thoại và âm thanh trên máy. Việc lưu cục bộ có thể hoàn tất trong khi bản dịch còn chờ. Khi thoát ứng dụng giữa phiên, chọn **Dừng, lưu và thoát** hoặc **Quay lại cuộc họp**.

### Theo dõi lời thoại

- **Tiếng Việt.** Trước khi bắt đầu họp trên macOS, mở **Tải ngôn ngữ → Nhận dạng tiếng Việt** hoặc menu ngôn ngữ. Chọn **Auto** để ưu tiên Gipformer khi đã tải, **TinyASR** để chỉ dùng TinyASR hoặc **Gipformer** để dùng gói này khi nhận dạng tiếng Việt. App ghi nhớ lựa chọn cho cả micro và âm thanh hệ thống. Gipformer cập nhật phụ đề khoảng 0,5 giây một lần. TinyASR có thể hiện chữ trong lúc chờ Gipformer khởi động. App chốt một dòng cho mỗi lượt nói của từng nguồn, ưu tiên kết quả Gipformer. Model này trả về chữ thường, không có dấu câu. Nếu model chậm, gặp lỗi hoặc không nhận được chữ, app giữ kết quả TinyASR.
- **Bật/tắt từng nguồn khi đang họp.** Bấm vào thanh mức âm **Micro**, **Ứng dụng** hoặc **Hệ thống** để ngừng thu và chép lời từ nguồn đó. Bấm lại để bật. Trên cửa sổ nổi, mở menu **…**. Thao tác này chỉ áp dụng trong Meeting Trans. Nếu muốn người khác không nghe thấy bạn, hãy tắt mic trong ứng dụng gọi. Khi tắt cả hai nguồn, đồng hồ vẫn chạy. Lựa chọn được giữ qua **Tạm dừng** và **Tiếp tục**, rồi đặt lại khi kết thúc phiên.
- **Lọc mic** mặc định bật. App giảm tiếng ù và tiếng nền đều của micro trước khi lưu AAC và chép lời. Nút cạnh đồng hồ mức âm cho phép bật hoặc tắt ngay trong phiên. Menu bộ dịch và menu dấu ba chấm trên cửa sổ nổi cũng có **Khử nhiễu mic**. Tiếng ứng dụng, lượt thử mức âm và các bản ghi cũ không qua bộ lọc.
- Giao diện mặc định là **English**. Dùng menu hình quả địa cầu ở thanh bên để chuyển sang **Tiếng Việt**.
- **Auto → EN + VI** hiển thị cả tiếng Anh và tiếng Việt. Bấm vào cụm ngôn ngữ để đổi tiếng gốc và chọn một hoặc nhiều tiếng trong mục **Dịch sang**. Nút bên cạnh cho biết bộ dịch đang dùng. Nếu người nói dùng một trong các tiếng đã chọn, app giữ nguyên dòng đó và chỉ dịch phần còn lại. Nguyên văn luôn hiện ở trên với chữ lớn hơn, kể cả khi chỉ chọn một đích. Các bản dịch nằm bên dưới với chữ nhỏ hơn.
- Khi thu một ứng dụng, bấm **Tạm dừng** để chọn lại ứng dụng trong **Nguồn âm thanh**, rồi **Tiếp tục**. Bấm **Mở nổi** để ẩn cửa sổ chính. Đóng cửa sổ nổi hoặc bấm mũi tên để quay lại mà không kết thúc phiên.

- Nguyên văn có thể xuất hiện khi người nói còn đang nói. Khi bật dịch, bản dịch tạm có thể cập nhật theo nguyên văn và được thay bằng kết quả cuối. Lịch sử lưu các lượt đã chốt.
- **Tự động cuộn** bật mặc định khi họp và theo dõi cả câu dịch đang dài ra. Nếu bản dịch dài hơn khung, app cuộn từng phần cách nhau 2 giây, giữ lại khoảng 28% chiều cao khung để đọc nối tiếp. Khi câu gốc nối dài, phần đã dịch vẫn hiển thị tạm trong lúc chờ bản mới. Cuộn lên để đọc lại, bấm mũi tên **Trở về trực tiếp** để tiếp tục. Có thể đổi chế độ trong menu dịch ở cửa sổ chính hoặc menu dấu ba chấm ở cửa sổ nổi. Chọn **Mở nổi** khi đang họp để hiển thị phụ đề cạnh Teams. Dùng **Khung** hoặc **Thanh** để đổi kiểu trong cùng phiên.
- Khi cuộn lên đọc lại trong **Khung**, bạn có thể chuyển sang **Thanh** rồi quay lại **Khung** mà vẫn giữ dòng đang đọc, kể cả khi có thêm lời thoại. Bấm **Trở về trực tiếp** để theo dõi câu mới nhất.
- Kéo cửa sổ nổi bằng tay nắm. Dùng **A− / A+** để chỉnh chữ và menu để ẩn nguyên văn, chỉnh độ đục, đổi đích dịch hoặc điều khiển phiên. Nút mũi tên mở lại cửa sổ chính. Có thể mở lại từng cửa sổ từ menu **Cửa sổ**. Đóng hoặc ẩn cửa sổ giữa phiên vẫn tiếp tục thu.

## Dịch văn bản và chuẩn bị câu trả lời

Ở màn hình **Cuộc họp mới**, bấm **Dịch thử** để dịch câu “Can we start the meeting?” sang tiếng Việt. Thao tác này chỉ dịch câu mẫu và không mở micro. Nếu đang xem lịch sử, mở menu dịch và chọn **Dịch thử một câu**.

Menu dịch ghi nhớ lựa chọn cho lần mở sau.

- **HY-MT1.5-1.8B** chạy trên máy, không cần khóa API. Nếu chưa có model và chưa chọn bộ dịch khác, app chỉ chép lời. Lần dịch đầu có thể mất thêm vài giây để nạp model. Khi dịch lỗi, app không tự chuyển sang Google. Hãy kiểm tra lại tên riêng, con số và thời hạn trong nguyên văn.
- **Google Translate Free** dùng giao diện web không chính thức qua thư viện libcurl của macOS, không yêu cầu API key hoặc cài thêm Python. Google có thể thay đổi giao diện hoặc giới hạn tần suất. Nếu gặp HTTP 429, hãy chờ rồi bấm **Thử dịch lại** cho phần chưa dịch.
- **Tắt dịch** ngừng gửi văn bản mới. Chép lời, lưu và nghe lại vẫn hoạt động trên máy.
- **Ngôn ngữ nguồn** cho phép chọn riêng **Ứng dụng** (hoặc **Hệ thống**) và **Micro**. Mặc định mỗi nguồn là **Auto**. App nhớ lựa chọn của từng nguồn khi mở lại. Chọn **VI** ở hàng **Micro** để luôn nhận giọng mic bằng tiếng Việt. Khi chuyển từ Auto sang VI giữa câu, app nhận lại phần đang nói bằng tiếng Việt và giữ nguyên các câu đã chốt. **Dịch sang** chỉ chọn ngôn ngữ hiển thị. Ví dụ **Micro · VI → EN** nghĩa là mic thu tiếng Việt và app dịch sang tiếng Anh. Khi họp trực tiếp chỉ có lựa chọn Micro. Cửa sổ nổi dùng chung các lựa chọn này.
- Khi chọn **Tự động theo lượt trả lời**, lời nói bằng các ngôn ngữ khác được dịch sang Việt. Với lời Việt, chế độ **Tự động** trong **Soạn câu trả lời** dùng lượt nói khác tiếng Việt đã chốt, đủ tin cậy và gần nhất trước lượt Việt. Khi họp online, ngữ cảnh lấy từ tiếng ứng dụng. Khi họp trực tiếp, ngữ cảnh lấy từ micro. Nếu nói tiếng Việt trước, chọn ngôn ngữ đích khi app hỏi. Lựa chọn tạm dùng đến khi có ngữ cảnh đối phương. Bạn cũng có thể khóa ngôn ngữ đích trong **Soạn câu trả lời** cho các lượt Việt tiếp theo.
- **Nói nháp qua micro.** Khi họp online, tắt mic trong Teams, kiểm tra mức micro trong Meeting Trans rồi nói tiếng Việt. Meeting Trans vẫn thu từ thiết bị và lưu lời nháp nói như một lượt thoại. Khi sẵn sàng trả lời, bật lại mic trong Teams.
- **Gõ câu nháp.** Trong phiên đang ghi hoặc đã tạm dừng, mở **Soạn câu trả lời**, gõ tiếng Việt và nhấn **Enter** hoặc bấm biểu tượng dịch trong ô soạn. **Shift+Enter** xuống dòng, **Esc** thu gọn và Enter xác nhận chữ trước nếu bộ gõ đang ghép chữ. App dùng đích bạn đã khóa hoặc lượt đối phương đã chốt gần nhất. Nếu chưa có đích, app hỏi trước khi dịch. Bản nháp dùng chung giữa cửa sổ chính và cả hai kiểu cửa sổ nổi. Dùng **Sao chép** để tự dán bản dịch. Để bỏ nháp và kết quả, nhấp chuột phải trong ô soạn và chọn **Xóa nháp và bản dịch**.

Chọn ngôn ngữ ở góc dưới bên trái để dùng cho cả câu gõ và câu nói đến hết cuộc họp. Bạn có thể đổi hoặc chọn **Tự động** bất cứ lúc nào.

## Lịch sử, phát lại và dữ liệu

Chọn phiên trong **Lịch sử** để đọc nguyên văn và bản dịch theo nguồn và mốc thời gian. Khi đã kết thúc thu, bấm ▶ ở một câu để nghe đúng nguồn trong khoảng thời gian của câu đó. Dùng **Phát cả cuộc họp** và thanh thời gian để nghe hai nguồn trên cùng trục thời gian. Thời gian tạm dừng được loại khỏi trục này. Mục **Khoảng thiếu âm thanh** liệt kê đoạn thiếu theo nguồn. Lịch sử vẫn đọc được khi phiên chỉ có văn bản hoặc tệp âm thanh bị thiếu.

Để lưu lời họp ra tệp văn bản, chọn cuộc họp và bấm **Xuất TXT** ở đầu cửa sổ chính. Chọn nơi lưu rồi bấm **Lưu**. Tệp UTF-8 có mốc thời gian, nguồn nói, nguyên văn và các bản dịch đã có. Bỏ chọn **Kèm bản dịch** nếu chỉ cần nguyên văn. Khi đang họp, tệp chỉ gồm những câu đã chốt lúc bấm **Xuất TXT**. Bản nháp trả lời và âm thanh không nằm trong tệp.

Với lượt có ngôn ngữ chưa chắc chắn và bản ghi phù hợp, dùng **Chép lại theo ngôn ngữ** để chọn tiếng Việt, Anh, Nhật, Trung hoặc Hàn. Dùng **Chép bù** khi app báo có khoảng chờ xử lý và âm thanh còn đọc được. Nếu cần xóa phiên đã kết thúc, chọn **Xóa cuộc họp…** và xác nhận. Thao tác xóa cả âm thanh, lời thoại và bản dịch của phiên đó.

Dữ liệu mặc định nằm trong `~/Library/Application Support/Meeting Trans/`. Lịch sử mới dùng `history.sqlite`, âm thanh AAC mono nằm trong `Audio/` dưới dạng các tệp M4A theo phiên và theo nguồn. App nhập lịch sử JSON cũ từ `Meetings/` theo ID phiên để tránh trùng. Phiên bị đóng đột ngột có thể xuất hiện dưới trạng thái **Bị gián đoạn**, với dữ liệu đọc được đã phục hồi và các khoảng thiếu nếu có.

### Quyền riêng tư và chi phí

- Âm thanh và lịch sử được giữ trên máy cho đến khi xóa. Xin sự đồng ý của người tham gia trước khi ghi. Hãy lưu ý cả lời nói nháp qua micro và âm thanh từ các tab khác của trình duyệt đã chọn.
- Khi bật Google, app gửi văn bản cần dịch, gồm câu tạm, câu cuối và bản nháp bạn chủ động bấm **Dịch**, kèm cặp ngôn ngữ. Audio được xử lý và lưu cục bộ. Bản nháp gõ và kết quả chỉ nằm trong bộ nhớ của phiên. **Sao chép** đưa bản dịch vào clipboard. Giữ tệp API key ở nơi riêng tư.
- Với AAC khoảng 64 kbps, dự trù khoảng **29 MB/giờ mỗi nguồn** hoặc **58 MB/giờ cho hai nguồn**, trước phần phụ trội của tệp và cơ sở dữ liệu.

## Xử lý sự cố

| Dấu hiệu | Cách xử lý |
| --- | --- |
| Thiếu quyền hoặc micro im lặng | Mở **Cài đặt quyền**, bật quyền tương ứng, mở lại app nếu macOS yêu cầu. Kiểm tra thiết bị mặc định trong **Cài đặt hệ thống → Âm thanh → Đầu vào**, rồi **Thử mức âm**. |
| Không thấy Teams hoặc trình duyệt, hoặc nguồn mất giữa phiên | Mở ứng dụng cần thu, cho phát âm thanh, rồi chọn tên ứng dụng trong **Nguồn âm thanh**. Khi đang thu, dùng **Chọn lại tiến trình** nếu app yêu cầu. Trong thời gian mất tiếng ứng dụng, micro có thể tiếp tục ghi và khoảng thiếu được đánh dấu theo nguồn. |
| Sai tiếng gốc hoặc bản dịch thiếu | Kiểm tra tiếng gốc, đích dịch và bộ dịch đang chọn. Dùng **Chép lại theo ngôn ngữ** nếu câu có âm thanh đủ để xử lý lại. |
| Dịch báo mất mạng, lỗi cấu hình hoặc quá hạn mức | Kiểm tra kết nối và chờ nếu bị giới hạn. Sau khi khắc phục, bật Google rồi bấm **Thử dịch lại** cho lời thoại đã lưu, hoặc bấm **Dịch** lại trong ô soạn. Các câu đã chốt dùng đích đã lưu khi thử lại. |
| Lịch sử mở được nhưng nút nghe lại bị khóa | Bấm **Dừng** nếu phiên hiện tại đang ghi hoặc đang tạm dừng. Phiên JSON cũ có thể chỉ có chữ. Với phiên có bản ghi, xem mục **Khoảng thiếu âm thanh** và thông báo tệp thiếu hoặc hỏng. |
| App báo chưa lưu đầy đủ hoặc ổ đĩa đầy | Giải phóng dung lượng rồi bấm **Thử lưu lại** nếu nút xuất hiện. Chờ lưu xong trước khi thoát. Kiểm tra phiên trong lịch sử và xem cảnh báo về phần thiếu. |

## Tự dựng trên Mac

Cài Xcode Command Line Tools, Python 3 và Rust kèm Cargo rồi chạy các lệnh sau trong thư mục gốc của repo.

```sh
./Scripts/build.sh
open "build/Meeting Trans.app"
```

Khi dựng nhiều lần trên cùng máy, đặt `MEETING_SIGN_IDENTITY` thành tên hoặc mã nhận diện của chứng chỉ ký mã Apple và dùng cùng đường dẫn app. Chữ ký ad hoc mặc định thay đổi khi tệp thực thi thay đổi, nên macOS có thể hỏi lại quyền thu âm.

Lần dựng đầu cần Python 3, Cargo và mạng để tải mã nguồn và thư viện. Bản mặc định tách model nhận giọng và dịch khỏi ứng dụng. Sau khi tải trong app, chép lời, dịch bằng HY-MT và phát lại hoạt động ngoại tuyến. Dịch qua Google cần mạng.

### Tài liệu thiết kế

[Bản mẫu cửa sổ chính](docs/mockups/meeting-layout.html) · [Bản mẫu cửa sổ nổi](docs/mockups/floating-window.html) · [Đặc tả thiết kế](docs/superpowers/specs/2026-12-31-meeting-trans-design.md)

## Kiểm tra và giới hạn

Chạy từ thư mục gốc sau khi đã chuẩn bị bản dựng và bộ TinyASR.

| Lệnh | Phạm vi |
| --- | --- |
| `codesign --verify --strict "build/Meeting Trans.app"` | Kiểm tra chữ ký của bundle cục bộ. |
| `./Scripts/check-launch.swift` | Mở và thoát bản đóng gói với kho trống riêng, không bắt đầu ghi âm. |
| `./Scripts/check-archive-endurance.sh` | Ghi và đọc lại hai nguồn âm thanh mẫu dài 60 phút ở tốc độ tăng tốc. |
| `./Scripts/check-hymt.sh` | Dịch sáu câu mẫu theo năm chiều bằng model đã tải, kiểm tra lỗi thiếu model. |
| `./Scripts/check-mvp.sh` | Mẫu Nhật, Anh, Việt, dịch qua API giả lập, lưu và mở lại SQLite, phát lại và phục hồi trên kho thử riêng. Nếu thiếu WAV, script tạo mẫu bằng giọng macOS. |
| `./Scripts/check-mac-live.sh` | Kiểm tra lọc mic, TinyASR, HY-MT và hai kiểu cửa sổ nổi bằng mẫu cục bộ. Chạy sau khi build và tạo mẫu qua check-mvp. |
| `./Scripts/check-transcript-scroll.sh` | Kiểm tra cuộn và giữ vị trí đang đọc trong cửa sổ kiểm thử. Cần phiên macOS có giao diện đồ họa. |
| `./Scripts/check-r1-speech.sh --self-test` | Tự kiểm cách tính chỉ số nhận dạng và độ trễ. |
| `./Scripts/check-r1-speech.sh` | Đo nhận dạng và độ trễ nguyên văn trên giọng tổng hợp Kyoko, Samantha và Linh. Xem đường dẫn kết quả ở dòng `R1 evidence directory`. Mã thoát 2 báo có tiếng dưới ngưỡng 19/20 trên mẫu sạch, với kết quả đã được ghi. |


Bản dịch tạm có thể thay đổi và độ trễ phụ thuộc vào tiếng nói, nguồn thu và mạng. Đổi ngôn ngữ giữa câu, tiếng ồn và nhiều người nói vào cùng một micro có thể làm sai lời chép hoặc ngôn ngữ. Nhãn nguồn chỉ cho biết âm thanh đến từ ứng dụng hay micro. Mỗi lần chỉ thu một phiên. Việc gửi tin nhắn và phát lời trả lời vào cuộc gọi do người dùng thực hiện trong Teams. Phạm vi hiện tại chưa có nhận diện người nói, tóm tắt, đồng bộ đám mây hoặc ghi âm sau khi thoát.

Nghiệm thu trên bản tích hợp còn cần cuộc gọi Teams Web và Desktop thật, micro phòng, đổi thiết bị, Google Translate Free trực tuyến, cửa sổ nổi khi Teams toàn màn hình hoặc chuyển Spaces, bộ gõ tiếng Việt và phép đo độ trễ, độ lệch phát lại trong phiên dài.
