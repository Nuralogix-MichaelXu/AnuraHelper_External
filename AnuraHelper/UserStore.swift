import Foundation
import Combine

/// Single source of truth for the logged-in users list.
///
/// - Runs on MainActor so all mutations are serialized on the main thread.
/// - Replaces the previous global mutable `SharedUsers` array.
@MainActor
final class UserStore: ObservableObject {
    static let shared = UserStore()

    @Published private(set) var users: [User] = []

    private init() {}

    func setUsers(_ users: [User]) {
        self.users = users
    }

    func append(_ user: User) {
        users.append(user)
    }

    func removeAll() {
        users.removeAll()
    }

    func updateUser(withKey key: String, _ mutate: (inout User) -> Void) {
        guard let idx = users.firstIndex(where: { $0.key == key }) else { return }
        mutate(&users[idx])
    }

    func updateAll(_ mutate: (inout User) -> Void) {
        for idx in users.indices {
            mutate(&users[idx])
        }
    }

    func first(where predicate: (User) -> Bool) -> User? {
        users.first(where: predicate)
    }

    func keys() -> [String] {
        users.map { $0.key }
    }
}