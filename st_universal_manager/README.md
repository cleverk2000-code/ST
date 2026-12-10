# ST Universal Manager — 0.2.2 개발 후보
HA OS/Supervised의 amd64/aarch64용 관리 애드온. 기존 Edge 런타임은 변경하지 않고 별도 관리 UI를 추가합니다.

설치: HA 설정 → 앱(애드온) → 앱 스토어 → 저장소 → https://github.com/cleverk2000-code/ST 추가 → ST Universal Manager 설치 → 시작 → 웹 UI 열기. Docker 이미지 빌드 시 npm/GitHub 연결 필요. HA OS/Supervised가 아닌 HA Container/Core는 앱을 지원하지 않습니다.

PC 필요 없음: HA 관리 UI에서 삼성 계정 OAuth 로그인(기본)을 사용합니다. 스마트폰에서 '삼성 계정 로그인 / 인증 확인'을 누르고 로그 새로고침 → 삼성 계정 로그인 열기 → 삼성 권한 승인. 휴대폰의 localhost 접속 오류 화면이 나타나면 주소창의 전체 http://localhost:포트/finish?code=... 주소를 복사하여 **동일 HA 관리자 로그인 화면에만** 붙여넣고 '로그인 완료'를 누르세요. 공식 CLI 3.0.1이 자체 PKCE 및 토큰 교환·갱신을 수행합니다. 애드온은 브라우저 실행과 localhost 콜백 전달만 처리하고 인증 코드나 비밀번호를 저장/로그 출력하지 않습니다. /data/oauth-cli에 CLI 인증 정보가 저장되어 재시작 후에도 유지되며 HA 백업에 포함될 수 있으므로 백업을 보호하세요. 실제 로그인/Edge 읽기 권한 확인 후 OAuth 작업을 허용합니다. 인증 취소·갱신 실패 시 재로그인(필요하면 저장된 삼성 인증 삭제 후 로그인). OAuth 로그인 실패 시 기존 임시 PAT 라디오 옵션으로 전환할 수 있으며 PAT는 브라우저 세션별 메모리에 최대 23시간만 보관합니다. 삼성 비밀번호를 애드온에 입력하지 마세요. 최초 로그인과 실제 업로드 권한은 사용자의 삼성 계정에서 실기 확인해야 합니다.

기본 7개 패키지는 기존 설치에 맞춘 것입니다. `zcl-controls` (ST MQTT ZCL Controls)는 별도 선택 항목입니다. 처음 설치할 때 해당 항목만 선택하고 신규 설치 허용을 체크한 뒤 사전 검증 및 업데이트를 실행하세요. SmartThings에서 호환 기기의 드라이버를 ST MQTT ZCL Controls로 변경해야 합니다. 기존 원본 드라이버와 기기는 삭제하지 않습니다. 버튼 이벤트는 기존 MQTT 이벤트 훅이 지원되는 경우 component별 HA event 엔티티로 노출됩니다. 허브/채널 ID는 최초 입력 후 기존 드라이버 확인 또는 빌드 계획 검증에 성공하면 `/data/target.local.json`에 자동 저장됩니다. 재시작·업데이트 후 자동 입력되며 변경 시에만 수정합니다. 새 값 검증이 실패하면 이전 저장값을 유지합니다. 이전 버전은 ID를 영구 저장하지 않았으므로 최초 1회 입력이 필요할 수 있습니다. 개인 ID나 PAT는 공개 소스에 내장하지 않습니다. 먼저 '기존 드라이버 확인'을 실행하세요. 소유 packageKey, 허브 설치 ID, 채널 할당 ID 및 채널을 대조합니다. '빌드 및 사전 검증'은 업로드 없음. '업데이트 실행'은 승인 체크 후 같은 packageKey로 업로드하고 반환된 driverId가 기존과 동일한지 확인한 뒤 버전 할당 및 설치합니다. ID 변경이면 할당/설치하지 않습니다. 성공 설치 버전을 다시 조회합니다. 중간 실패 시 자동 롤백하지 않으며 로그에서 이미 적용된 패키지 확인. 신규 설치는 별도 승인 옵션이며 기기 드라이버 변경은 하지 않습니다.

공통 MQTT 내장을 선택하면 기존 Master 설정 대신 로컬 파일에서 받은 공통 연결 정보를 빌드에 삽입합니다. 기본 site home, 패키지 family, 기존 토픽/unique_id 및 설정 필드 유지. 기기별 Export OFF는 계속 유효. GitHub에는 암호 없음. 단, 개인 빌드 패키지는 삼성 서버에 업로드되므로 암호가 패키지에 포함됩니다. 전용 최소 권한 MQTT 계정 사용 및 채널 비공개 유지 권장. 저장 선택 시 애드온 /data에 0600 파일로 저장하며 HA 백업에 포함될 수 있습니다. PAT는 저장하지 않으며 OAuth 인증은 위와 같이 별도로 보관합니다. 임시 빌드는 작업 완료 후 삭제. 빌드 캐시는 원본 공개 소스만 보존. 내장 없이 업데이트하면 기존 Master 설정 사용. 기존 기기 및 HA 엔티티 ID 유지 목표이며 실기 검증 전까지 한 패키지씩 적용 권장.

현재 UI는 기존 7개 관리, ZCL Controls 선택 설치 및 신규 설치 옵션에 집중합니다. 타사 소스 등록 UI, 자동 드라이버 변경, Rules 관리, 자동 원본 업데이트 은 미구현. 실제 HA 설치·삼성 인증·업데이트 테스트 전 개발 후보입니다.

### TS011F 정전 복구 설정 (0.1.8)
`st-zigbee-switch`만 업데이트한 후 SmartThings 기기 설정의 `TS011F Power Restore`에서 `Always on`, `Always off`, `Restore previous state` 중 원하는 값을 선택합니다. 초기값 `Keep existing setting`은 전원 동작을 변경하지 않습니다. 공유 전력측정 스위치 프로필에 설정이 표시될 수 있으나 실제 쓰기는 TS011F / _TZ3000_5f43h46b에만 수행합니다. Tuya OnOff 0x8002 설정 명령만 전송하며 릴레이 즉시 ON/OFF는 하지 않습니다. 마지막 전송값은 실제 기기 확인값이 아닙니다. 다시 보내려면 Keep existing setting으로 변경하고 약 3초 이상 기다린 후 원하는 값을 다시 선택하세요. 실제 전원 복구를 안전한 상태에서 검증하세요. 기기 제조사의 무인 재가동 허용 여부도 확인하세요.

### MQTT reconnect fix (0.1.9)
Update only `st-zigbee-switch` initially. Keep the original hub/channel, package key, MQTT configuration and site; do not delete existing devices or discovery entities. Use a valid temporary PAT, check the existing driver, preflight, then apply the update. Verify real broker heartbeat and switch state reports after deployment. Reconnect pacing and worker recovery were simulated; the exact original hub-side exception remains unconfirmed.

### MQTT stability hardening (0.2.1)
OAuth remains unchanged. A 5-second watchdog checks worker progress; after 40 seconds without progress it cancels and attempts to close the stalled socket, and recreates the worker after the previous worker exits. It cannot recover a frozen entire Edge process. State updates use a fair, coalescing queue, prioritizing offline flags and fresh button events, with four queued sends per cycle and a 5-second button event expiry. Cache/snapshot errors are isolated to the affected device; retry at the next snapshot. Availability is not an independent Zigbee liveness probe. Keep the existing packageKey, site, hub/channel and MQTT settings. Install each existing driver family separately and verify operation before proceeding. No re-pairing or removal is required. The manager update alone does not install updated Edge drivers.

### EF00 Presence General 1 (0.2.2)
선택 설치 항목 `ef00-presence-general-1` 추가. 기존 8개 패키지를 선택 해제하고 이 항목만 선택한 뒤 신규 설치 허용, 기존 공통 MQTT 설정 유지, 사전 검증 및 업데이트를 실행합니다. 고정 원본의 핑거프린트/프로필을 그대로 유지하고 별도 packageKey를 사용합니다. 실제 기기의 드라이버 변경은 SmartThings에서 확인해야 합니다. 기존 General 2 전용 radar query 기능은 이 패키지에 추가하지 않습니다.
