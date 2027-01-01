# 노트픽(NotePic) iOS 앱

`https://n.withpic.app` 을 WKWebView 로 띄우는 아이폰 앱(iPhone 전용, 세로 고정).

- Bundle ID: `app.withpic.note` · 표시 이름: `NotePic` (한국어: `노트픽`)
- 버전: `CFBundleShortVersionString` = `MARKETING_VERSION`(1.0.0), `CFBundleVersion` = `CURRENT_PROJECT_VERSION`(1)
- 마이크·카메라: 웹의 `getUserMedia` 요청을 `requestMediaCapturePermissionFor` 에서 노트픽 도메인만 허용한다(`NSMicrophoneUsageDescription`, `NSCameraUsageDescription` — 목소리로 노트 만들기, 사진 찍기·문서 스캔). 소리는 기기 안에서만 받아쓰고 서버로 보내지 않는다
- 같은 망의 다른 기기로 원음 보내기(WebRTC, STUN·TURN 없음): `NSLocalNetworkUsageDescription`
- 파일 고르기: 웹의 `<input type="file">` → `runOpenPanelWith` 에서 파일 앱 선택 창(`UIDocumentPickerViewController`, 복사본으로 받음)
- 웹과의 다리 `ShellBridge.swift` + `shell.js`(번들 리소스, 문서 시작에 심음): 웹에서는 `window.webkit.messageHandlers.NotePicShell` 로 보이고 우리 주소의 본 화면에서만 쓸 수 있다
  - 내려받기(`<a download>` 의 `blob:`·`data:`)는 384KB 조각으로 받아 임시 폴더에 두고 공유 창을 띄운다(‘파일에 저장’, 에어드롭, 카톡 등)
  - `navigator.share`(글·주소, 파일 하나) → `UIActivityViewController`
  - `navigator.wakeLock` → 녹음하는 동안 `isIdleTimerDisabled` 로 화면을 켜 둔다
  - `speechSynthesis` 가 없는 WebView 에는 빈 껍데기를 둔다
- 서버 첨부 파일(`/f/…`, `application/octet-stream`)은 `WKDownload` 로 받아 공유·‘파일에 저장’ 창으로 넘긴다
- 바깥 링크는 사파리로, 카카오·Google 로그인 화면은 웹뷰 안에서 쿠키를 유지한 채 진행한다. 노트에 담은 YouTube 영상(iframe, `youtube-nocookie.com`)은 앱 안에서 보여 준다
- 안전 영역: 웹뷰를 상태바·홈 인디케이터 안쪽에 고정하고 남는 영역은 웹 배경색(`#F4F4F4`)으로 채운다. 노트픽은 밝은 화면 하나만 써서 앱 외관을 늘 밝게 둔다
- 오프라인: 연결 실패 시 다시 시도 화면 표시
- 알림(웹 푸시)은 WKWebView 가 지원하지 않아 이 셸에는 넣지 않았다
- 서명 자격(entitlements)은 따로 없다(Apple 로그인·Push·Associated Domains 를 쓰지 않음). App ID `app.withpic.note` 만 있으면 자동 서명된다

## 빌드 · 업로드

이번 작업에서는 저장소 안에 `ios/` 소스와 `project.yml` 까지만 준비했다. 빌드는 공개 미러(예: `lcscom/notepic-ios`)나 `lcscom/sendpic` 의 워크플로(다른 앱들의 `*-ios.yml` 처럼 `macos-26-intel` 에서 XcodeGen → 아카이브 → App Store Connect API 키로 업로드)를 붙이면 된다.
비밀값(`.p8`, API 키)은 저장소에 두지 않는다.
