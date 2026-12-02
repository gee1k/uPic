import Foundation
import UPicUI

@MainActor enum AppEnvironment {
    static let launch: Result<AppModel, Error> = Result {
        #if DEBUG
        let directory = ProcessInfo.processInfo.environment["UPIC_TEST_STORAGE_NAME"].map {
            FileManager.default.temporaryDirectory.appendingPathComponent(URL(fileURLWithPath: $0).lastPathComponent, isDirectory: true)
        } ?? ProcessInfo.processInfo.environment["UPIC_TEST_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        let directory: URL? = nil
        #endif
        return try AppModel(directory: directory, backgroundIdentifier: directory == nil ? (Bundle.main.bundleIdentifier ?? "uPic") + ".transfers" : nil)
    }
    static var model: AppModel? { try? launch.get() }
}
