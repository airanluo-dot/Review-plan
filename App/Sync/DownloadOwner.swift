import StudyStore

extension CloudModel {
    var unboundDownloadOwner: DownloadOwner {
        let context = account.map { "-" + $0.credentialContext } ?? ""
        return DownloadOwner(
            profile: LibraryLocation.profile + context, libraryID: access.location.id,
            userID: account?.userID)
    }

    var downloadOwner: DownloadOwner {
        guard canUseAccount, let selected = binding else { return unboundDownloadOwner }
        return DownloadOwner(
            profile: LibraryLocation.profile, libraryID: access.location.id,
            userID: selected.key.userID, bindingID: selected.id)
    }

    func permitsDownloadOwner(_ candidate: DownloadOwner, existingLink: Bool) -> Bool {
        candidate == downloadOwner || (existingLink && canUseAccount && candidate == unboundDownloadOwner)
    }
}
