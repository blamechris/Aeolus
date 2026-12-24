import Foundation
import Testing

@testable import AeolusXPC

/// The helper admits the app by code-signing identifier, and the identifier lives in two
/// places that nothing links at compile time: `AeolusClientIdentifier.app`, which the helper's
/// client requirement is built from, and the `Aeolus` target in `project.yml`, whose
/// `PRODUCT_BUNDLE_IDENTIFIER` the app's generated Info.plist takes by reference, so `codesign`
/// signs the app with it.
///
/// A drift is silent in the same way `CommandLineIdentifierDriftTests` and
/// `HelperIdentifierDriftTests` describe: the app still builds, signs and runs, and its reads
/// still work, but every connection to an installed helper is refused. From the client's side
/// that refusal looks like "no helper installed", so the app can never take manual control
/// and the failure reads as an installation problem (#330).
///
/// Like those, these read `project.yml` as text through `ProjectTarget`, which refuses a key
/// declared twice. What Xcode resolves, and what the built app is signed with, they cannot see.
@Suite("App — the identifier matches the build definition")
struct AppIdentifierDriftTests {

    @Test("The pinned identifier is the app's PRODUCT_BUNDLE_IDENTIFIER")
    func productBundleIdentifierMatches() throws {
        let target = try ProjectTarget.load("Aeolus")
        let declared = try target.value(of: "PRODUCT_BUNDLE_IDENTIFIER")
        #expect(declared == AeolusClientIdentifier.app)
    }

    /// Compared against the requirement the helper actually builds, not only against the
    /// constant it is built from, as `CommandLineIdentifierDriftTests` does for `fanctl`.
    @Test(
        "The helper's client requirement names the identifier project.yml gives the app",
        arguments: ClientAuthorisationFixtures.variants
    )
    func requirementNamesTheDeclaredIdentifier(variant: ClientRequirementVariant) throws {
        let declared = try ProjectTarget.load("Aeolus").value(of: "PRODUCT_BUNDLE_IDENTIFIER")
        let text = try ClientAuthorisationFixtures.text(variant: variant)
        #expect(text.contains("identifier \"\(declared)\""))
    }
}
