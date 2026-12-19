import Testing
import Yams

@testable import VimActionConfig

/// A smoke test that the targets and dependencies actually link.
/// (Yams is this repository's first external dependency, so resolving and linking it must be verified at least once.)
@Test
func yamsDependencyLinks() throws {
    let node = try #require(try Yams.compose(yaml: "apps:\n  com.foo: true\n"))
    #expect(node.mapping?["apps"]?.mapping?["com.foo"]?.bool == true)
}
