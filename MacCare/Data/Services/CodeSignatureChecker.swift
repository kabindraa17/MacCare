import Foundation
import Security

/// Checks how programs and apps are signed. Must run off the main actor.
protocol CodeSignatureChecking: Sendable {
    /// Checks the program or app at `url`. A quick check validates the program itself; a deep one
    /// also checks every file in an app, which can take minutes for large apps.
    func signature(of url: URL, deep: Bool) async -> SignatureState
}

/// Checks signatures with the Security framework, offline. Checks can run in parallel.
///
/// Nothing is cached: an app's folder keeps its modification date when a file inside it changes,
/// so a cached result could hide exactly the change a check is meant to find.
struct CodeSignatureChecker: CodeSignatureChecking {
    /// `kSecCSNoNetworkAccess` from `CSCommon.h`, which Swift doesn't import by name.
    private static let noNetworkAccess: UInt32 = 1 << 29

    @concurrent
    func signature(of url: URL, deep: Bool) async -> SignatureState {
        Self.check(url, deep: deep)
    }

    /// The signature of `url`, from the Security framework.
    static func check(_ url: URL, deep: Bool) -> SignatureState {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode else {
            return .unreadable
        }

        // Never ask the network: MacCare works offline, and the App Sandbox wouldn't allow it.
        var flags = SecCSFlags(rawValue: noNetworkAccess)
        if deep {
            flags.insert(SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures))
        } else {
            flags.insert(SecCSFlags(rawValue: kSecCSDoNotValidateResources))
        }

        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, nil, &error)
        error?.release()
        switch status {
        case errSecSuccess:
            break
        case errSecCSUnsigned:
            return .unsigned
        case errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSBadResource, errSecCSResourcesNotSealed,
             errSecCSResourcesNotFound, errSecCSResourcesInvalid, errSecCSBadMainExecutable, errSecCSInfoPlistFailed,
             errSecCSResourceDirectoryFailed, errSecCSResourceRulesInvalid, errSecCSBadNestedCode,
             errSecCSSignatureUntrusted, errSecCSStaticCodeChanged, errSecCSBadDictionaryFormat, errSecCSBadBundleFormat:
            return .broken
        default:
            // Permission errors and anything else MacCare can't interpret: never call it broken.
            return .unreadable
        }

        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any] else {
            return .unreadable
        }
        let signatureFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
        if signatureFlags & SecCodeSignatureFlags.adhoc.rawValue != 0 || certificates.isEmpty {
            return .adHoc
        }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        let signer = certificates.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }

        if satisfies(code, "anchor apple") { return .apple }
        // Mac App Store apps, and iPhone and iPad apps from the App Store that run on Apple silicon.
        if satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists")
            || satisfies(code, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.3] exists") {
            return .appStore
        }
        if satisfies(code, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists") {
            return .developerID(team: team, signer: signer, isNotarized: satisfies(code, "notarized"))
        }
        return .otherCertificate(team: team, signer: signer)
    }

    /// Whether the already-validated code meets a requirement, without reading it all again.
    private static func satisfies(_ code: SecStaticCode, _ requirementText: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: noNetworkAccess | kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
