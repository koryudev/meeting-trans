# Meeting Trans — Thiết kế ứng dụng phiên dịch cuộc họp trên macOS

**31/12/2026 · Bản đề xuất chờ duyệt · Phương án A, một tiến trình native**

Người dùng cần hiểu sếp đang nói gì bằng tiếng Nhật hoặc Anh, chuẩn bị câu trả lời từ tiếng Việt ngay trong cuộc họp, rồi nghe lại đúng đoạn để kiểm tra chi tiết. Tiêu chí quan trọng nhất là theo kịp cuộc trò chuyện trong khi vẫn nhìn được nội dung chia sẻ trên Teams.

## 1. Phạm vi và quyết định

| Đã chốt với người dùng | Hành vi cần đạt |
|---|---|
| Teams Web, Teams Desktop, họp trực tiếp | Thu tiếng cuộc họp và micro khi online, dùng một micro khi cùng phòng |
| TinyASR trên máy và Google Translate | Tự nhận diện Nhật, Anh, Việt theo lượt nói. Dịch hai chiều bằng văn bản |
| Tự động và thủ công | Câu Việt theo ngôn ngữ đối phương gần nhất hoặc đích Nhật/Anh người dùng chọn |
| Chuẩn bị câu trả lời · phương án C | Nói qua micro hoặc gõ tiếng Việt để dịch sang Nhật/Anh trong cả ba kiểu họp |
| Hybrid | Hiện lời đang nói, dịch tạm, sau đó thay bằng câu hoàn chỉnh |
| Cửa sổ chính xếp dọc | Nguyên văn ở trên, bản dịch nổi bật ở dưới |
| Hai dạng cửa sổ nổi | Đổi giữa thanh phụ đề và khung hội thoại trong cùng phiên |
| Lịch sử có âm thanh | Lưu lời gốc, bản dịch, thời gian và âm thanh. Chọn câu để nghe lại |
| Phương án A | Một ứng dụng SwiftUI và AppKit, xử lý trong cùng tiến trình |

Các lựa chọn chi tiết dưới đây là đề xuất kỹ thuật. Giữ nền tảng hiện có là Mac Apple Silicon chạy macOS 15 trở lên. Ưu tiên Teams Web trên Brave theo bản đang có, cho chọn trình duyệt khác qua cùng bộ chọn nguồn và ghi rõ trình duyệt nào đã được kiểm thử. Dùng Google Cloud Translation Basic v2 với API key như mã hiện tại. SQLite và M4A là đề xuất cho dữ liệu mới.

Ngoài phạm vi phiên bản này có phát giọng dịch vào cuộc gọi, tự gửi câu trả lời, nhận diện danh tính từng người, tóm tắt AI, đồng bộ đám mây và dịch vụ chạy sau khi thoát app. Tìm kiếm toàn văn, xuất tài liệu và đổi tên hàng loạt có thể xem xét sau.

## 2. Các phương án đã cân nhắc

| Phương án | Lợi ích | Chi phí và giới hạn |
|---|---|---|
| **A · Một ứng dụng native, đã chọn** | Tái sử dụng mã Swift, dùng chung trạng thái giữa các cửa sổ, ít bước cài đặt | Sự cố tiến trình dừng cả thu âm và dịch. Cần lưu tăng dần và phục hồi phiên dang dở |
| B · Giao diện và dịch vụ nền riêng | Dịch vụ có thể tiếp tục ghi khi giao diện khởi động lại | Phải đồng bộ trạng thái, quyền, kết nối và vòng đời hai tiến trình |

A phù hợp với một người dùng trên một máy. Phiên thuộc ứng dụng, độc lập với vòng đời từng cửa sổ. Chỉ cân nhắc tách dịch vụ khi có yêu cầu ghi liên tục qua sự cố giao diện.

## 3. Trải nghiệm trong một cuộc họp

### Chuẩn giao diện đã chọn

Hai mockup gốc dưới đây là chuẩn đối chiếu khi triển khai SwiftUI và AppKit. Quy đổi kích thước CSS sang pt theo tỷ lệ 1:1 ở cỡ chữ mặc định, cho phép co giãn theo kích thước cửa sổ và chữ hệ thống.

- [Cửa sổ chính · A xếp dọc](../../mockups/meeting-layout.html). Sidebar 231 pt màu #1e2036, logo sóng tím, danh sách lịch sử và nguồn âm ở đáy. Vùng nội dung trắng, trạng thái ghi trên phải, nhãn cặp tiếng và mốc thời gian ở đầu từng lượt. Nguyên văn 15 pt màu #64687b, bản dịch 19 pt đậm hơn ở dưới. Câu trả lời màu #087469, câu tạm nền #f4f3ff. Thanh dưới chứa đích dịch, soạn và điều khiển phiên.
- [Cửa sổ nổi · cả hai kiểu](../../mockups/floating-window.html). Dùng phần #float với nền #151725 độ đục 94%, góc 17 pt, thanh kéo có nhãn ngôn ngữ, ẩn/hiện gốc, A−/A+ và nút mở chính. Phụ đề 640 pt và khung 394 pt chuyển trực tiếp, chữ dịch mặc định 21 pt, nguyên văn nhỏ hơn màu #c2c6dd.
- Phần chọn phương án của trang thử, phòng họp minh họa và dữ liệu mẫu chỉ phục vụ so sánh. Tích hợp các chức năng thêm sau khi duyệt mockup vào thanh điều khiển và ô soạn có thể thu gọn. Khi nghiệm thu, so sánh ảnh chụp app native ở cả ba trạng thái với hai tệp này.

### Bắt đầu

1. Chọn **Teams Web**, **Teams Desktop** hoặc **Họp trực tiếp**. Với Web, hiển thị trình duyệt và phạm vi thu toàn bộ âm thanh của ứng dụng đã chọn, kể cả tab khác. Với Desktop, tìm Teams đang chạy và xác nhận đúng nguồn. Khi họp trực tiếp chỉ yêu cầu micro.
2. Hiển thị mức âm từng nguồn, thiết bị micro, trạng thái model, dung lượng và trạng thái dịch. Gợi ý dùng tai nghe khi họp online để tránh chép lặp tiếng loa. Thử mức âm trước khi ghi chỉ dùng bộ nhớ.
3. Chọn **Dịch qua Google** để cho phép gửi văn bản, gồm cả câu tạm. Mặc định tắt khi mở ứng dụng như bản hiện có. Nếu thiếu cấu hình, cho phép ghi và chép lời cục bộ với trạng thái rõ ràng.
4. Bấm **Bắt đầu**. Chỉ hiện chấm đỏ và đồng hồ sau khi nguồn thu, tệp ghi và bản ghi phiên đều sẵn sàng. Khi thiếu quyền hoặc nguồn, chỉ rõ cách mở cài đặt hoặc chọn lại nguồn.

### Chuẩn bị câu trả lời bằng giọng nói hoặc bàn phím

**Nói qua micro.** Khi đang ghi, lời nói nháp được thu, chép và lưu trong lịch sử như các câu nói khác. Tắt tiếng trong Teams chỉ ảnh hưởng đến âm thanh gửi vào cuộc gọi.

Đề xuất dùng thao tác tắt tiếng sẵn có của Teams. Khi muốn nói nháp riêng, người dùng tắt micro **trong Teams**, kiểm tra mức micro của Meeting Trans, nói tiếng Việt rồi đọc bản dịch. Khi sẵn sàng, bật lại micro trong Teams và trả lời. Meeting Trans thu trực tiếp từ thiết bị, không tự điều khiển hay suy đoán trạng thái tắt tiếng của Teams. Hiển thị lời nhắc “Tắt mic trong Teams trước khi nói nháp” ở menu dịch lời Việt. Nếu micro bị tắt bằng phần cứng, cả hai ứng dụng có thể mất tín hiệu. Khi họp cùng phòng, người trong phòng vẫn nghe lời nói trực tiếp.

**Gõ tiếng Việt.** Bấm **Soạn câu trả lời** ở cửa sổ chính hoặc biểu tượng bàn phím trên một trong hai kiểu cửa sổ nổi. Ô soạn mở ngay tại chỗ, phụ đề tiếp tục cập nhật. Khi họp trực tiếp, có thể gõ để chuẩn bị câu trả lời trong lúc người khác đang nói.

~~~text
Soạn câu trả lời                 Tiếng Việt → [Tự động · Anh ▾]
[Tôi sẽ gửi bản thử lúc hai giờ.                       ] [Dịch]
I’ll send the test build at 2 PM.                     [Sao chép]
~~~

- Chỉ lấy tiêu điểm bàn phím khi người dùng mở ô soạn. Enter để dịch, Shift+Enter để xuống dòng. Khi bộ gõ đang ghép chữ, Enter xác nhận chữ trước. Esc thu gọn và trả tiêu điểm về cửa sổ trước đó. Nút **Xóa** bỏ cả câu nháp lẫn bản dịch.
- Dùng chung một bản nháp cho cửa sổ chính và hai dạng nổi. Đổi cửa sổ, thu gọn hoặc tạm dừng ghi vẫn giữ bản nháp và cho phép dịch. **Sao chép** đưa bản dịch vào clipboard để người dùng tự sử dụng. App không gửi tin nhắn vào Teams.
- Đề xuất chỉ giữ nội dung gõ và kết quả trong bộ nhớ đến khi xóa hoặc kết thúc phiên. Không tạo đoạn hội thoại, mốc phát lại hoặc bản ghi SQLite từ nội dung gõ. Nếu người dùng đọc câu trả lời thành tiếng, micro ghi nhận lượt nói đó theo quy tắc thông thường.

### Cửa sổ chính

~~~text
Meeting Trans     Họp tiến độ dự án                 ● 08:35   [Mở nổi]
Đang họp          Teams Web · Brave + micro         [Tạm dừng] [Dừng]
                  ────────────────────────────────────────────────────
Lịch sử           08:12  Teams · JA → VI
 Hôm qua          今週の進捗はいかがですか？
 28 thg 12        Tuần này công việc tiến triển thế nào rồi?

                  08:19  Micro · VI → JA
                  Tôi đã hoàn thành phần đăng nhập.
                  ログイン機能の実装が完了しました。

                  08:26  Teams · EN → VI                  Đang dịch tạm
                  Can we test it this afternoon?
                  Chiều nay mình kiểm thử được không?

                  Dịch lời Việt sang [Tự động · Anh ▾]   [Trở về trực tiếp]
                  [Soạn câu trả lời]
~~~

Dùng nền sáng, thanh bên xanh đậm, tím cho bản dịch đang cập nhật và xanh ngọc cho câu trả lời. Luôn có nhãn chữ cho trạng thái. Bản dịch lớn hơn nguyên văn. Khi cuộn lên, giữ vị trí và hiện nút trở về trực tiếp. Chỉ cập nhật câu đang thay đổi, tránh tạo nhiều dòng cho cùng một câu. Sắp theo thời điểm bắt đầu, dùng thứ tự nguồn và ID để phân xử khi trùng mốc.

### Cửa sổ nổi

~~~text
Thanh phụ đề                           Khung hội thoại
⠿  EN → VI   ●   [Khung] [A− A+] [↗]   ⠿ ●  [Thanh] [A− A+] [↗]
Can we test it this afternoon?         JA → VI   Tiến độ thế nào rồi?
Chiều nay mình kiểm thử được không?    VI → JA   ログイン機能が完成しました。
                                       EN → VI   Chiều nay thử được không?
~~~

- Một NSPanel luôn nổi trên cửa sổ họp khi bật, tránh giành tiêu điểm bàn phím của Teams. Hỗ trợ kéo, đổi kích thước, ẩn nguyên văn, cỡ chữ và độ trong suốt. Lưu vị trí từng kiểu, giới hạn trong vùng hiển thị khi đổi màn hình. Kiểm thử riêng Teams toàn màn hình và chuyển Spaces.
- Thanh mặc định gần mép dưới, rộng khoảng 640 pt. Hiển thị lượt mới nhất, ưu tiên lời từ Teams khi hai nguồn trùng nhau. Khung mặc định rộng 394 pt, hiện khoảng ba lượt gần nhất và cho cuộn. Cả hai dùng bố cục dọc, có thể mở menu để đổi đích, tạm dừng hoặc dừng. Hiện rõ trạng thái ghi, dịch tạm, lỗi và mất nguồn.
- Chuyển kiểu ngay trên thanh tiêu đề, giữ nguyên câu đang đọc và cấu hình dịch. Nút ↗ mở lại cửa sổ chính. Đóng panel chỉ ẩn panel. Khi đóng cửa sổ chính trong lúc ghi, giữ panel hoặc hiện lại panel để luôn có thao tác dừng. Menu ứng dụng cho mở lại cửa sổ chính.
- Khi bấm **Thoát** trong lúc ghi, đề nghị dừng và lưu hoặc quay lại phiên. Đợi hoàn tất ghi cục bộ trước khi thoát. Cửa sổ nổi chỉ mô phỏng trong mockup, cần kiểm chứng khả năng nổi thực tế trên macOS.

### Lịch sử

Chọn phiên theo ngày giờ và thời lượng. Mỗi dòng hiện nguồn, cặp ngôn ngữ, khoảng thời gian, lời gốc và bản dịch cuối. Bấm ▶ để nghe phần âm thanh của đúng nguồn từ đầu đến cuối câu. Bấm câu khác sẽ dừng đoạn trước. Thanh thời gian chung cho nghe cả cuộc họp với hai nguồn đồng bộ. Hiển thị khoảng thiếu âm thanh và cho đọc chữ khi tệp hỏng hoặc phiên cũ chỉ có chữ. Trong lúc ghi vẫn xem được lịch sử, khóa phát lại để tránh micro thu nhầm. Khi xóa phiên đã kết thúc, xác nhận một lần với tên phiên và thông báo xóa cả âm thanh.

## 4. Quy tắc ngôn ngữ

| Tình huống | Quyết định |
|---|---|
| Nghe tiếng Nhật hoặc Anh | Dịch sang Việt. Cập nhật ngữ cảnh từ câu đối phương đã chốt và đủ tin cậy |
| Nghe tiếng Việt, chế độ tự động | Dịch theo câu Nhật/Anh hợp lệ gần nhất kết thúc trước khi câu Việt bắt đầu |
| Gõ tiếng Việt | Dùng chung bộ chọn đích với giọng nói. Khi bấm Dịch, lấy đích thủ công hoặc ngôn ngữ đối phương đã chốt gần nhất. Nếu chưa có, yêu cầu chọn Nhật/Anh trước khi gửi. Gắn nhãn đích thực tế vào kết quả và giữ đến lần dịch tiếp theo. Câu gõ không thay đổi ngữ cảnh đối phương |
| Người dùng nói Việt trước | Hiện ngay hai nút Nhật và Anh. Lưu nguyên văn, chờ chọn đích cho các câu đang chờ. Lựa chọn này làm mặc định tạm cho tới câu đối phương hợp lệ đầu tiên |
| Chọn Nhật hoặc Anh thủ công | Chỉ ghi đè đích của câu Việt đang mở và các câu Việt tiếp theo. Vẫn cập nhật ngữ cảnh ngầm. Chọn lại Tự động để dùng ngữ cảnh mới nhất |
| Hai nguồn nói chồng | Duy trì hai lượt riêng. Khi online, chỉ nguồn ứng dụng được cập nhật ngữ cảnh đối phương. Ở phòng họp, dùng lượt Nhật/Anh trên micro, gắn nhãn Micro |
| Ngôn ngữ chưa chắc chắn | Giữ nhãn tạm, chờ thêm tiếng. Nếu vẫn chưa chắc khi chốt, cho chọn lại tiếng gốc và chép lại từ bản ghi. Tránh thay đổi ngữ cảnh tự động |

Ví dụ, sau câu Nhật lúc 08:12, câu Việt lúc 08:19 dịch sang Nhật. Sau câu Anh lúc 08:26, câu Việt tiếp theo dịch sang Anh. Nếu khóa Nhật, câu Anh vẫn dịch sang Việt. Đích của câu đã chốt được lưu riêng để thử lại sau khi mất mạng. Khởi tạo lại ngữ cảnh khi mở cuộc họp mới.

Chốt ngữ cảnh theo mốc âm thanh, độc lập thứ tự Google trả kết quả. Nếu nguồn kia xử lý chậm, đợi các lượt liên quan chốt ngôn ngữ trước khi lưu đích cuối, cho phép hiển thị dự đoán tạm. Lượt thay đổi ngôn ngữ giữa câu hoặc nhiều người cùng nói vào một micro có thể sai. Đơn vị nhận diện là đoạn giọng nói, chưa cam kết phân tách từng từ đa ngôn ngữ.

### Phân biệt khóa tiếng nói và khóa đích dịch

Chọn tiếng gốc cố định Nhật hoặc Anh chỉ tác động tới âm thanh ứng dụng khi họp online. Micro vẫn tự nhận cả ba tiếng. Khi họp trực tiếp, dùng tự động ba tiếng và ẩn điều khiển khóa tiếng gốc. Luôn cho phép khóa đích dịch của câu Việt ở cả ba kiểu họp. Giữ khả năng đọc các phiên cũ đã khóa tiếng gốc và chế độ cố định của bộ kiểm thử cũ.

## 5. Kiến trúc một tiến trình

~~~mermaid
flowchart LR
  A[Teams hoặc trình duyệt] --> C[Core Audio tap]
  B[Micro] --> D[AVFoundation]
  C --> E[Đồng hồ phiên và hàng đợi từng nguồn]
  D --> E
  E --> F[Ghi M4A từng nguồn]
  E --> G[VAD và TinyLID]
  G --> H[TinyASR JA EN VI]
  H --> I[Điều phối câu và chọn đích]
  T[Ô soạn tiếng Việt] --> U[Chọn đích khi bấm Dịch]
  I -->|Ngữ cảnh và lựa chọn đích| U
  U --> V[Dịch nháp qua Google]
  V --> L
  I --> J[Google Cloud Translation]
  I --> K[(SQLite)]
  J --> K
  F --> K
  I --> L[Trạng thái phiên]
  J --> L
  L --> M[SwiftUI và NSPanel]
  K --> N[Lịch sử và phát lại]
  F --> N
~~~

| Điểm tích hợp hiện tại | Thay đổi đề xuất |
|---|---|
| Sources/MeetingTrans.swift | Tách vòng đời phiên khỏi cửa sổ, dùng chung dữ liệu cho cửa sổ chính và NSPanel. Thay hành vi thoát theo cửa sổ cuối khi đang thu |
| Sources/CaptureModel.swift, AppAudioTap.swift, AudioMetrics.swift | Bỏ giới hạn nguồn Brave ở luồng sử dụng thực. Tìm tiến trình âm thanh của ứng dụng đã chọn, xử lý đổi PID, thiết bị và mất nguồn |
| Sources/TinyASR.swift | Tách trạng thái theo nguồn, nhận diện sớm bằng TinyLID, xử lý sự kiện partial và commit, giữ mốc thời gian |
| Scripts/prepare-tinyasr.sh và Scripts/build.sh | Xác minh gói model chứa vi ở revision ghim, đóng gói và kiểm tra tải đủ ba ngôn ngữ, TinyLID và VAD trên máy ngoại tuyến |
| Sources/MeetingModel.swift | Điều phối phiên, hàng đợi dịch, lựa chọn đích, trạng thái phục hồi và đồng bộ giao diện |
| Sources/CloudTranslation.swift | Truyền cả nguồn và đích theo từng yêu cầu, giữ cấu hình Google hiện có và xử lý lỗi |
| Sources/MeetingStore.swift | Kho SQLite, nhập JSON cũ, liên kết đoạn âm thanh. Tách bộ ghi và phát âm thanh khỏi giao diện |

Luồng giao diện trên MainActor nhận snapshot của phiên. Mỗi nguồn có hàng đợi tuần tự riêng. Callback âm thanh chỉ sao chép mẫu và thời gian vào vùng đệm giới hạn. Việc nén, chạy model, truy vấn SQLite và gọi mạng diễn ra ngoài callback và luồng giao diện. Khi quá tải, ưu tiên ghi âm, bỏ bớt cập nhật tạm và dùng âm thanh đã ghi để xử lý bù. Nếu bộ ghi không theo kịp, báo khoảng mất mẫu và dừng an toàn khi lỗi kéo dài.

## 6. Dịch Hybrid và tính nhất quán

**Luồng gõ.** Dùng chung CloudTranslator với lời nói, bỏ qua TinyLID và TinyASR. Chỉ gửi văn bản có nội dung khi người dùng yêu cầu dịch và đã bật Google. Khi thiếu cấu hình hoặc mất mạng, giữ nội dung để người dùng thử lại. Mỗi yêu cầu có ID phiên, ID yêu cầu và phiên bản nháp. Bỏ phản hồi cũ khi sửa, xóa, dịch lại, tắt Google hoặc kết thúc phiên. Yêu cầu dịch nháp có hàng đợi riêng, không chặn phụ đề. Các bước bên dưới áp dụng cho giọng nói.

Bản hiện có gom cả lượt rồi mới nhận diện trong chế độ tự động. TinyLID hiện bị giới hạn ở ja,en. Để có phụ đề sớm cần thay luồng này và đo thực tế trên máy đích.

1. Chuẩn hóa một nhánh mono 16 kHz cho nhận dạng. VAD phát hiện tiếng nói, cấp ID lượt và lưu đệm phần đầu. Thử TinyLID với ja,en,vi sau khoảng 0,8 giây có tiếng, đánh giá lại nếu tín hiệu yếu. Ngưỡng xác suất và độ dài cửa sổ được hiệu chỉnh bằng mẫu thật. Giữ lựa chọn nguồn cố định Nhật/Anh của phiên bản cũ khi người dùng cần.
2. Khi có dự đoán đủ tin cậy, đẩy lại phần đầu vào đúng model rồi tiếp tục streaming. Ghép các từ commit với phần partial mới nhất gồm open và tail. Khi đổi dự đoán, tái xử lý đệm của lượt mở, thay nội dung cùng ID. Với lượt dài, tách ở biên từ đã chốt gần 15 giây để giới hạn bộ nhớ.
3. Hiển thị lời gốc ngay khi nhận được. Chỉ gửi bản tạm có thay đổi sau khoảng 400 ms ổn định, tối đa một lần mỗi 1,2 giây mỗi nguồn, giữ bản tạm mới nhất. Nếu câu kết thúc sớm, gửi thẳng câu cuối. Các mốc này là tham số thử nghiệm.
4. Khi gặp ngắt lời hoặc dừng phiên, gọi finish và lưu câu cuối trước khi chờ mạng. Ưu tiên dịch câu cuối hơn bản tạm. Tái sử dụng bản dịch tạm nếu văn bản và cặp ngôn ngữ khớp chính xác. Lịch sử chỉ ghi kết quả cuối.
5. Mỗi tác vụ mang ID phiên, ID đoạn, phiên bản nội dung, nguồn, đích và loại tạm/cuối. Chỉ nhận kết quả đúng phiên bản còn hiệu lực. Câu đã chốt từ chối kết quả tạm trễ. Khi đổi đích, sửa ngôn ngữ hoặc xóa phiên, vô hiệu hóa tác vụ cũ.
6. Khi mất mạng, giữ nguyên văn và đích. Thử lại có giới hạn cho lỗi mạng, 429 và 5xx với khoảng chờ tăng dần, tôn trọng Retry-After. Lỗi cấu hình cần sửa trước. Sau khi mở lại app chỉ gửi lại khi người dùng bật dịch và chọn **Thử dịch lại**. Tắt dịch hủy hàng đợi và bỏ qua phản hồi đến muộn.

## 7. Ghi âm và lưu trữ

Thư mục gốc là `~/Library/Application Support/Meeting Trans/`. Đề xuất `history.sqlite` và `Audio/<meeting-id>/<source>/<sequence>.m4a`. Mỗi nguồn dùng AAC mono khoảng 64 kbps, tương đương khoảng 29 MB mỗi giờ mỗi nguồn trước phần phụ trội. Xoay tệp khoảng 30 giây để giới hạn thiệt hại nếu app bị tắt đột ngột. Tệp đang ghi dùng tên tạm, hoàn tất rồi đổi tên nguyên tử.

| Bảng | Trường và ràng buộc chính |
|---|---|
| meetings | id UUID, started_at UTC, ended_at, duration_ms, mode, app_bundle, language_mode, state, title |
| segments | id UUID, meeting_id, source, start_ms, end_ms, source_lang, target_lang, text, translation, translation_state, revision, error_code |
| audio_chunks | meeting_id, source, sequence, start_ms, end_ms, relative_path, state. Khóa ghép theo phiên, nguồn, thứ tự |
| gaps | meeting_id, source, start_ms, end_ms, reason để biểu diễn mất nguồn |
| legacy_imports | id phiên cũ, trạng thái nhập hoặc đã xóa để tránh nhập lặp |

- Dùng thời gian đơn điệu chung, quy đổi timestamp của hai nguồn về mili giây từ đầu phiên. Khi tạm dừng, chốt đoạn và tệp, loại thời gian dừng khỏi trục phát lại. Khi mất một nguồn, giữ khoảng trống trên trục chung. Đo độ trôi trong cuộc họp dài. Khi nghe lại, tìm mọi tệp giao với khoảng câu của đúng nguồn và ghép theo timestamp, kể cả câu qua biên tệp.
- Bật khóa ngoại và giao dịch SQLite. Lập chỉ mục theo phiên, thời điểm và nguồn. Một hàng đợi ghi cho các cập nhật. Tạo hàng audio_chunks trước khi mở tệp, đánh dấu sẵn sàng sau khi đổi tên. Khi mở lại, đối soát tệp đang ghi, tệp đã đổi tên và hàng chưa hoàn tất. Khôi phục phần đọc được, đánh dấu khoảng hỏng. Phiên dở chuyển thành **Bị gián đoạn**.
- Nhập từng JSON cũ trong Meetings/ theo UUID bằng giao dịch. Giữ nguyên ID, ngày giờ, nguồn desktop/microphone, ánh xạ brave và room, đổi giây sang ms. Nếu thiếu ngôn ngữ đoạn, dùng chế độ cố định của phiên khi có. Đích cũ là Việt cho Nhật/Anh. Đưa pending về trạng thái có thể thử lại. Bỏ qua tệp lỗi có thông báo, giữ tệp gốc khi nhập. Chạy lại không sinh bản trùng.
- Khi xóa, đánh dấu đang xóa, ngừng phát và hủy việc dịch, xóa các tệp của đúng phiên kể cả JSON cũ tương ứng rồi xóa dữ liệu liên quan. Giữ dấu đã xóa để tránh nhập lại. Nếu lỗi, báo phần còn lại và tiếp tục khi mở lại.

## 8. Vòng đời và quyền riêng tư

~~~text
Sẵn sàng → Chuẩn bị → Đang ghi ⇄ Tạm dừng → Đang lưu → Đã lưu
                         └──────────────────→ Đang lưu
~~~

- Nếu khởi động lỗi, đóng nguồn đã mở, thu hồi tài nguyên và dọn phiên trống. Chặn bấm bắt đầu hai lần. Một phiên hoạt động tại một thời điểm.
- Nếu Teams đổi tiến trình, thử kết nối lại đúng ứng dụng. Hiện cảnh báo, ghi khoảng thiếu tiếng, tiếp tục micro. Không tự chuyển sang thu toàn hệ thống. Khi thiết bị thay đổi, cập nhật định dạng và bắt đầu đoạn mới. Khi máy ngủ, tạm dừng và yêu cầu tiếp tục sau khi thức.
- Khi bấm dừng từ bất kỳ cửa sổ nào, ngừng nhận mẫu, xả bộ đệm, chốt ASR và M4A rồi lưu trạng thái phiên. Không chờ Google để xác nhận lưu cục bộ. Nếu hết dung lượng, dừng thu, báo phần cuối chưa lưu và bảo toàn các đoạn đã hoàn tất.
- Âm thanh và lịch sử nằm trên máy, giữ tới khi xóa. Khi bật Google, chỉ gửi văn bản cần dịch và tham số ngôn ngữ. Các bản tạm có thể tăng số ký tự tính phí. Giữ tệp cấu hình API key riêng như hiện tại. Giới hạn quyền thư mục cho chủ tài khoản. Loại khóa, văn bản và mẫu âm thanh khỏi log vận hành.

## 9. Kiểm chứng và tiêu chí nghiệm thu

Báo cáo cũ xác nhận thu Brave và micro với tín hiệu thử, nhận dạng mẫu Nhật/Anh và dịch qua mô phỏng. Cuộc gọi Teams thật, Google thật, tiếng Việt, chất lượng micro trong phòng và độ trễ Hybrid cần đo riêng. [Báo cáo thử nghiệm](../../../Evidence/mvp.md)

| Kịch bản | Điều kiện đạt |
|---|---|
| Ba kiểu họp | Thử trên Teams Web Brave, Teams Desktop và micro phòng. Mỗi nguồn có mức âm, chép được lời, phát lại đúng nguồn. Thử cả tai nghe và khi đổi thiết bị |
| Soạn bằng bàn phím | Thử gõ tiếng Việt có dấu, chọn đích khi chưa có ngữ cảnh, dịch tự động và đổi đích thủ công. Chuyển qua cả ba giao diện khi đang gõ. Phụ đề tiếp tục chạy, nội dung được giữ và sao chép đúng |
| Vòng đời câu nháp | Kiểm tra không gửi từng phím gõ, không gửi khi tắt Google. Mô phỏng phản hồi trễ, mất mạng và thử lại. Sau khi dừng phiên, bản nháp biến mất và lịch sử chỉ chứa các lượt nói |
| Đổi ngôn ngữ | Chạy JA → VI → EN → VI, nói Việt trước, khóa Nhật rồi trả về tự động. Kiểm tra đích đã lưu cả sau khi dịch lại |
| Hybrid | Mỗi lượt có một dòng đang cập nhật. Đảo thứ tự phản hồi tạm/cuối, đổi đích khi chờ, xác nhận lịch sử chỉ còn bản cuối |
| Tốc độ | Đo p50 và p95 từ tiếng nói đầu tiên tới lời gốc, bản dịch đầu tiên và từ lúc ngừng nói tới bản dịch cuối. Mục tiêu p50 bản dịch đầu tiên trong 2 giây với mạng ổn định. Ghi rõ máy, mạng và số mẫu |
| Chất lượng | Dùng tối thiểu 20 lượt mỗi ngôn ngữ gồm câu ngắn, số, tên riêng và thuật ngữ. Đối chiếu ngôn ngữ, lỗi ký tự Nhật, lỗi từ Anh/Việt và nội dung dịch với mẫu chuẩn. Báo riêng câu chọn sai đích |
| Cửa sổ | Đổi hai dạng nổi nhiều lần, đóng rồi mở cửa sổ chính, đổi màn hình khi Teams toàn màn hình. Phiên giữ nguyên ID, âm thanh liên tục và thao tác gõ trong Teams còn hoạt động |
| Ghi và nghe lại | Thử cuộc họp 60 phút, tạm dừng, hai nguồn nói chồng và câu qua ranh giới tệp. Sai lệch phát lại mục tiêu dưới 250 ms so với mốc đã lưu ở đầu và cuối phiên |
| Sự cố | Mô phỏng lỗi API, mất nguồn, đầy đĩa, đóng cưỡng bức lúc đang ghi và khi đang xóa. Mở lại đọc được mọi đoạn đã chốt, có cảnh báo phần thiếu, không trùng dữ liệu |
| Tương thích và riêng tư | Nhập hai lần bộ JSON gồm bản cũ, tệp hỏng và pending. Kiểm tra số phiên, bản dịch, xóa rồi mở lại. Khi tắt Google, số yêu cầu dịch bằng 0 |

**Ngưỡng nghiệm thu đề xuất.** Trên bộ câu rõ tiếng, một người nói mỗi lượt, nhận diện đúng tối thiểu 19/20 lượt cho từng ngôn ngữ, tính lượt không xác định là chưa đạt. Với ngôn ngữ đầu vào đã biết đúng, mọi ca kiểm thử chọn đích phải đúng, kể cả khóa thủ công và khi phản hồi đảo thứ tự. Nếu không đạt, điều chỉnh nhận diện và kiểm thử lại trước khi dùng trong họp thật. Đo riêng tiếng ồn và nói chồng để tránh che khuất sai số. Với cả hai bản Teams, kiểm tra đầu bên kia nghe được lời trả lời sau khi bật mic và không nghe thấy lời nháp khi tắt mic trong Teams, trong khi Meeting Trans vẫn chép được câu Việt.

## 10. Phần giao cho người triển khai

Người triển khai chọn cấu trúc file Swift, chiến lược quản lý bộ đệm, chi tiết SQLite, ngưỡng VAD/TinyLID và tối ưu số luồng sau đo đạc. Cần xác nhận tên gói tiếng Việt, khả năng TinyLID nhận vi, ánh xạ tiến trình Teams và giới hạn toàn màn hình trước khi coi các mục đó là đã hỗ trợ. Các thông số tốc độ, nén và kích thước cửa sổ là mục tiêu khởi điểm.

### Tài liệu đối chiếu

- [TinyASR tại phiên bản dự án đang dùng](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84) · [Sự kiện streaming](../../../build/tinyasr/upstream/include/tinyasr.h) · [Nhận diện ngôn ngữ](../../../build/tinyasr/upstream/include/tinylid.h)
- [Hướng dẫn bản hiện tại](../../../README.md) · [Kiểm thử thu âm](../../../Evidence/capture.md) · [Cấu hình gọi Google hiện có](../../../Sources/CloudTranslation.swift)
