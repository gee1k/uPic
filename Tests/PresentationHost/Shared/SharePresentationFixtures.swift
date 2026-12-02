import Foundation

/// Shared expectations for the standalone component app and its real UI tests.
/// These values do not identify an account, a library, or an actual upload.
enum SharePresentationFixtures {
    static let successID = UUID(uuidString: "F0C215A0-0120-4000-8000-000000000001")!
    static let failureID = UUID(uuidString: "F0C215A0-0120-4000-8000-000000000002")!
    static let prefix = "旅行照片_同一相册_需要完整名称确认上传结果_"
    static let successName = prefix + "海边日出第一张_原始文件.heic"
    static let failureName = prefix + "山间日出第二张_原始文件.heic"
    static let failureMessage = "测试失败：访问权限不足，请检查上传目标。"
}
