# App Icon 은 Icon Composer `.icon` 단독이다 — legacy 경로는 회색 플레이트가 강제된다

- **결정일**: 2026-08-02

## 결정

- App Icon 은 `VimAction/AppIcon.icon` 패키지 하나로 배선한다. legacy `AppIcon.appiconset` 은 두지 않는다
- `.icon` 패키지는 `Assets.xcassets` 안이 아니라 **옆**에 둔다. Xcode 가 `.icon` 을 `.xcassets` 와 같은 급의 독립 입력으로 다룬다
- Icon Composer 에 넣는 벡터는 stroke 가 아니라 외곽선 fill 이어야 한다. 마크를 고칠 때도 같은 제약이다

## 근거

- 실측: macOS 26 은 legacy 아이콘(icns·appiconset)을 밝은 회색 플레이트 안에 약 62% 크기로 강제 합성한다. `NSWorkspace.icon(forFile:)` 이 돌려주는 이미지, 시스템 설정 목록이 이 형태다
- full-bleed PNG 로 프로브 번들을 만들어 대조했지만 아이콘 면적만 커지고 플레이트는 남았다. legacy 경로인 이상 벗어날 수 없다
- `.icon` 배선 후 같은 프로브에서 플레이트가 사라지고 16~128px 전 크기에서 정상 렌더됐다
- 열린 stroke path 를 그대로 넣으면 path 가 암묵적으로 닫혀 Liquid Glass 가 글자 획이 아니라 삼각형에 걸린다
- 배포 하한이 macOS 14 라([20260812_deployment-target-macos-14.md](20260812_deployment-target-macos-14.md)) 14~15 에서는 Xcode 가 `.icon` 에서 자동 생성하는 평면화 폴백에 의존한다. 실기기 확인 기록은 없다
- 검증 함정: 증분 빌드 뒤에도 시스템이 번들 경로별 아이콘 캐시로 옛 아이콘을 돌려준다. `xcodebuild clean build` 로 해소된다
- 검증 함정: DerivedData 개발 빌드는 시스템 설정 목록에서 빈 아이콘으로 뜬다. `/Applications` 로 복사해 `lsregister` 재등록하면 해소된다

## 기각한 대안

| 대안 | 기각 이유 |
|---|---|
| legacy appiconset 유지 (같은 날 처음 택했던 안) | 회색 플레이트를 피할 수 없다. "마스킹 차이는 육안으로 드러나지 않는다"는 위 실측으로 반증됐다 |
| full-bleed PNG 로 appiconset 교체 | 플레이트가 남고 macOS 권장 여백 규격만 버린다 |
| `.icon` 과 appiconset 병존 | 이름이 둘 다 `AppIcon` 이라 충돌한다 |
