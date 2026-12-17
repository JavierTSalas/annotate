import AnnotateCore
import Foundation

/// The Drive folder of one session, with the link that people open.
public struct SessionFolderLink: Equatable, Sendable {
    public var folderId: String
    public var link: String

    public init(folderId: String, link: String) {
        self.folderId = folderId
        self.link = link
    }
}

extension DriveClient {
    /// The session folder in Drive (`Annotate/<sessionId>`), created now when the
    /// upload has not made it yet. Use it to write the link into a calendar event
    /// before the upload ends. The sync finds the same folder by name and reuses it.
    /// Call it before the sync starts or after it has made the folder, not while
    /// both could create it at the same moment.
    public func sessionFolder(sessionId: String, root: DriveRootFolder) async throws -> SessionFolderLink {
        let parent = try await root.id(client: self)
        let folder = try await findOrCreateFolder(named: sessionId, in: parent)
        return SessionFolderLink(folderId: folder.id, link: folder.webViewLink ?? Self.folderLink(id: folder.id))
    }

    /// Shares a folder that Annotate made with several people, one permission each.
    /// Emails are compared without case, and each one is shared once.
    /// `drive.file` allows it for folders that the app created.
    ///
    /// - Returns: the emails that Drive refused, with the error. An empty result means all are shared.
    @discardableResult
    public func share(folderId: String, emails: [String], role: ShareRole = .reader,
                      sendNotificationEmail: Bool = false) async throws -> [String: DriveError] {
        var seen = Set<String>()
        var failed: [String: DriveError] = [:]
        for raw in emails {
            let email = raw.trimmingCharacters(in: .whitespaces)
            guard !email.isEmpty, seen.insert(email.lowercased()).inserted else { continue }
            do {
                try await share(id: folderId, email: email, role: role, notify: sendNotificationEmail)
            } catch {
                let driveError = DriveError.from(error)
                // Sign-in and network problems stop the whole share; the caller retries.
                if driveError.kind == .auth || driveError.kind == .keychain || driveError.kind == .offline { throw driveError }
                failed[email] = driveError
            }
        }
        return failed
    }
}

extension SyncJob {
    /// The link to the session folder in Drive, once the sync has made the folder.
    public var driveFolderLink: String? {
        guard destination == .google, let id = remoteFolders[""] else { return link }
        return DriveClient.folderLink(id: id)
    }
}
