// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VimActionCore",
    products: [
        .library(name: "VimEngine", targets: ["VimEngine"]),
        .library(name: "VimActionConfig", targets: ["VimActionConfig"]),
    ],
    dependencies: [
        // 설정 파서 전용 의존. VimEngine은 의존을 선언하지 않아 Yams가 엔진으로 새지 않는다.
        // Package.resolved는 커밋한다 — 라이브러리가 아니라 앱이라 재현 가능한 빌드가 우선이고,
        // 파서 강건성 테스트가 Yams 스칼라 해석(`yes`→bool 등)에 의존해 버전이 갈리면 CI와
        // 로컬 결과가 달라진다. 워크스페이스 쪽 Package.resolved도 같은 이유로 커밋한다.
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0")
    ],
    targets: [
        .target(name: "VimEngine"),
        .testTarget(name: "VimEngineTests", dependencies: ["VimEngine"]),
        .target(
            name: "VimActionConfig",
            dependencies: ["VimEngine", .product(name: "Yams", package: "Yams")]
        ),
        .testTarget(name: "VimActionConfigTests", dependencies: ["VimActionConfig"]),
    ]
)
