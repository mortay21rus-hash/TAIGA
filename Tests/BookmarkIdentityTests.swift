import Foundation

@main struct BookmarkIdentityTests {
 static func main() throws {
  func check(_ value: Bool, _ name: String) {
   guard value else { print("FAIL \(name)"); exit(1) }
   print("PASS \(name)")
  }
  let fixtures=URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("fixtures")
  let data=try Data(contentsOf:fixtures.appendingPathComponent("bookmarks-guid-source.json"))
  let original=try ChromiumBookmarkImport.parse(data,sourceID:"/owned/original/Bookmarks")
  let copy=try ChromiumBookmarkImport.parse(data,sourceID:"/owned/fresh-copy/Bookmarks")
  check(original==copy,"a copied GUID export keeps the same record identities")
  check(original.bookmarks.count==2 && Set(original.bookmarks.map(\.id)).count==2 &&
        original.bookmarks[0].url==original.bookmarks[1].url,
        "intentional duplicate URLs with different source GUIDs remain separate")
  var legacy=try JSONDecoder().decode(BookmarkLibrary.self,from:Data(contentsOf:fixtures.appendingPathComponent("bookmarks-legacy-two-copies.json")))
  check(legacy.bookmarks.count==4 && legacy.folders.count==4,"frozen315 fixture contains two actual import namespaces")
  let native=Bookmark(id:"native-extra",title:"Native",url:"https://native.test/",folderID:legacy.bookmarks.last!.folderID)
  let child=BookmarkFolder(id:"native-child",title:"Custom",parentID:legacy.folders.first{$0.title=="Empty"}!.id)
  legacy.bookmarks.append(native);legacy.folders.append(child)
  let merged=try legacy.merging(copy)
  check(merged.bookmarks.count==3 && merged.folders.count==3,
        "reimport reconciles legacy copies instead of adding a third namespace")
  check(merged.bookmarks.filter{$0.url=="https://example.test/shared"}.count==2,
        "legacy cleanup preserves the source's genuine duplicate records")
  let retained=merged.bookmarks.first{$0.id==native.id}!
  check(retained.title==native.title && retained.url==native.url &&
        retained.folderID==copy.bookmarks[0].folderID,
        "native bookmark identity and contents survive with its folder reference remapped")
  check(merged.folders.first{$0.id==child.id}?.parentID==copy.folders.first{$0.title=="Empty"}?.id,
        "custom child folders keep their remapped imported parent")
  try merged.validate()
  check(try merged.merging(original)==merged,"reimporting another path again is exactly idempotent")
  let preview=BookmarkImportPreview(source:fixtures.appendingPathComponent("bookmarks-guid-source.json"),profile:"personal",baseline:legacy,imported:copy)
  check(preview.addedBookmarks==0 && preview.addedFolders==0 &&
        preview.updatedBookmarks==0 && preview.updatedFolders==0,
        "preview recognizes identical legacy records through their source identities")
  check(preview.duplicateBookmarks==2 && preview.duplicateFolders==2,
        "preview counts only repeated import identities, not genuine duplicate URLs")
  let cleanPreview=BookmarkImportPreview(source:fixtures,profile:"personal",baseline:merged,imported:copy)
  check(cleanPreview.duplicateBookmarks==0 && cleanPreview.duplicateFolders==0,
        "a reconciled library has no further duplicate import identities")
  var edited=legacy;edited.bookmarks[0].title="Edited locally"
  let changed=BookmarkImportPreview(source:fixtures,profile:"personal",baseline:edited,imported:copy)
  check(changed.updatedBookmarks==1,"preview reports any changed legacy copy before replacement")
  let unrelated=BookmarkLibrary(bookmarks:[Bookmark(id:"native-identical",title:"Shared",url:"https://example.test/shared")],folders:[])
  check(try unrelated.merging(copy).bookmarks.count==3,"native same-URL entries are never removed by semantic deduplication")
  let malformedGUID=Data(#"{"roots":{"bookmark_bar":{"type":"folder","guid":"not-a-guid","name":"Local","children":[]}}}"#.utf8)
  check(try ChromiumBookmarkImport.parse(malformedGUID,sourceID:"one") != ChromiumBookmarkImport.parse(malformedGUID,sourceID:"two"),
        "non-UUID identifiers remain scoped to their separate source files")
  let conflict=BookmarkLibrary(bookmarks:[],folders:[BookmarkFolder(id:copy.bookmarks[0].id,title:"Existing folder")])
  do { _=try conflict.merging(copy);print("FAIL a cross-type identity conflict must fail closed");exit(1) }
  catch { print("PASS a cross-type identity conflict fails before mutation") }
 }
}
