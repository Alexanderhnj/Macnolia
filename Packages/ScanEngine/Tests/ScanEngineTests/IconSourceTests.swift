import Testing
@testable import ScanEngine

@Suite("Icon sources")
struct IconSourceTests {
    private let home = "/Users/me"

    private func decide(_ path: String, folder: Bool = false, fda: Bool = false) -> IconSource {
        IconSource.decide(path: path, home: home, isFolder: folder, fullDiskAccess: fda)
    }

    @Test func specialFoldersUseTheirSystemIcons() {
        #expect(decide("/Users/me", folder: true) == .system("HomeFolderIcon"))
        #expect(decide("/Users/me/Downloads/", folder: true) == .system("DownloadsFolder"))
        #expect(decide("/Users/me/Desktop", folder: true) == .system("DesktopFolderIcon"))
        #expect(decide("/Applications", folder: true) == .system("ApplicationsFolderIcon"))
        #expect(decide("/Users/me/Library/Mobile Documents", folder: true) == .system("SidebariCloud"))
        #expect(decide("/Volumes/Backup", folder: true) == .system("SidebarExternalDisk"))
        // Even with Full Disk Access the special folders keep their system icon.
        #expect(decide("/Users/me/Documents", folder: true, fda: true) == .system("DocumentsFolderIcon"))
    }

    @Test func protectedPlacesNeverOpenTheFile() {
        #expect(decide("/Users/me/Desktop/Report.PDF") == .type(ext: "pdf", isFolder: false))
        #expect(decide("/Users/me/Documents/Taxes", folder: true) == .type(ext: "", isFolder: true))
        #expect(decide("/Users/me/Library/Containers/com.x/Data/a.db") == .type(ext: "db", isFolder: false))
        #expect(decide("/Volumes/Backup/movie.mov") == .type(ext: "mov", isFolder: false))
        // Not fooled by a similar prefix.
        #expect(decide("/Users/me/DesktopPictures/a.png") == .file)
    }

    @Test func elsewhereAndWithFullDiskAccessTheFileGivesItsIcon() {
        #expect(decide("/Applications/Safari.app") == .file)
        #expect(decide("/Users/me/Developer/app/build", folder: true) == .file)
        #expect(decide("/Users/me/Desktop/Report.pdf", fda: true) == .file)
    }
}
