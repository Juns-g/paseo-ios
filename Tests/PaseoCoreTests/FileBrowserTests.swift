import Foundation
import Testing
@testable import PaseoCore

@Test func filePathsNormalize() {
    #expect(FilePath.normalized("") == ".")
    #expect(FilePath.normalized(".") == ".")
    #expect(FilePath.normalized("./src//app/") == "src/app")
    #expect(FilePath.normalized("src/../lib") == "lib")
    #expect(FilePath.normalized("/Users/me/") == "/Users/me")
    #expect(FilePath.join(".", "README.md") == "README.md")
    #expect(FilePath.join("src", "main.swift") == "src/main.swift")
}

@Test func filePathParentAndName() {
    #expect(FilePath.parent(of: ".") == nil)
    #expect(FilePath.parent(of: "src") == ".")
    #expect(FilePath.parent(of: "src/app/x.ts") == "src/app")
    #expect(FilePath.parent(of: "/etc") == "/")
    #expect(FilePath.name(of: "src/app/x.ts") == "x.ts")
    #expect(FilePath.absolute("src/x", in: "/Users/me/repo/") == "/Users/me/repo/src/x")
    #expect(FilePath.absolute(".", in: "/Users/me/repo") == "/Users/me/repo")
    #expect(FilePath.absolute("x", in: "/") == "/x")
}

@Test func breadcrumbTrail() {
    #expect(Breadcrumb.trail(for: ".", rootTitle: "repo") == [Breadcrumb(title: "repo", path: ".")])
    #expect(Breadcrumb.trail(for: "src/app/", rootTitle: "repo") == [
        Breadcrumb(title: "repo", path: "."),
        Breadcrumb(title: "src", path: "src"),
        Breadcrumb(title: "app", path: "src/app"),
    ])
}

@Test func entriesSortDirectoriesFirstInFinderOrder() {
    let entries = [
        FileEntry(name: "b.txt", path: "b.txt", kind: .file),
        FileEntry(name: "src", path: "src", kind: .directory),
        FileEntry(name: "file10", path: "file10", kind: .file),
        FileEntry(name: "A.md", path: "A.md", kind: .file),
        FileEntry(name: "docs", path: "docs", kind: .directory),
        FileEntry(name: "file2", path: "file2", kind: .file),
    ]
    #expect(FileEntry.sorted(entries).map(\.name) == ["docs", "src", "A.md", "b.txt", "file2", "file10"])
}

@Test func byteCountFormatting() {
    #expect(ByteCount.format(0) == "0 B")
    #expect(ByteCount.format(999) == "999 B")
    #expect(ByteCount.format(1_000) == "1.0 KB")
    #expect(ByteCount.format(1_234) == "1.2 KB")
    #expect(ByteCount.format(56_789) == "57 KB")
    #expect(ByteCount.format(999_999) == "1.0 MB")
    #expect(ByteCount.format(3_400_000_000) == "3.4 GB")
}

@Test func previewKindByName() {
    #expect(FilePreviewKind.classify("main.swift") == .text)
    #expect(FilePreviewKind.classify("README.md") == .text)
    #expect(FilePreviewKind.classify("Makefile") == .text)
    #expect(FilePreviewKind.classify(".gitignore") == .text)
    #expect(FilePreviewKind.classify("photo.JPG") == .image)
    #expect(FilePreviewKind.classify("report.pdf") == .other)
    #expect(FilePreviewKind.classify("archive.tar.gz") == .other)
    #expect(FilePreviewKind.classify("noext") == .other)
}

@Test func fileEntryDecodesBridgeShape() throws {
    let json = #"{"path":"src","entries":[{"name":"a.ts","path":"src/a.ts","kind":"file","size":12,"modifiedAt":1700000000000}]}"#
    let listing = try JSONDecoder().decode(DirectoryListing.self, from: Data(json.utf8))
    #expect(listing.entries.first?.modified == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(listing.entries.first?.size == 12)
}

@Test func fileDatesFollowTheGivenLanguage() {
    let date = Date(timeIntervalSince1970: 1_796_786_220)  // 2026-12-09 03:17 UTC
    let utc = TimeZone(identifier: "UTC")!
    let chinese = FileDate.format(date, locale: Locale(identifier: "zh-Hans_CN"), timeZone: utc)
    #expect(chinese.contains("2026年"))
    #expect(chinese.contains("03:17"))
    #expect(!chinese.contains("Dec"))
    #expect(FileDate.format(date, locale: Locale(identifier: "en_US"), timeZone: utc).contains("Dec"))
}

@Test func pathsShowTheHomeDirectoryAsTilde() {
    #expect(PathDisplay.abbreviated("/Users/me/code/example-workspace") == "~/code/example-workspace")
    #expect(PathDisplay.abbreviated("/Users/me") == "~")
    #expect(PathDisplay.abbreviated("/home/dev/src/") == "~/src/")
    #expect(PathDisplay.abbreviated("/root/x") == "~/x")
    #expect(PathDisplay.abbreviated("/tmp/a") == "/tmp/a")
    #expect(PathDisplay.abbreviated("/Users/") == "/Users/")
}
