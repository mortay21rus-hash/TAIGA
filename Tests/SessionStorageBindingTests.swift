import Foundation

@main struct SessionStorageBindingTests {
 static func check(_ value: Bool, _ label: String) { precondition(value, label); print("PASS \(label)") }
 static func binding(_ tab: Int32, _ namespace: String) -> Data {
  let body = SessionImportFixture.int(tab) + SessionImportFixture.string(namespace)
  return SessionImportFixture.command(19, SessionImportFixture.int(Int32(body.count)) + body)
 }
 static func main() throws {
  let a = "11111111_2222_3333_4444_555555555555", b = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
  let tabs = SessionImportFixture.window(10) + SessionImportFixture.tab(11) + SessionImportFixture.tab(12, index: 1)
  let data = SessionImportFixture.file(tabs + binding(11, a) + binding(12, b))
  let ordinary = try ChromiumSessionImport.parse(data, sourceID: "owned-source")
  check(ordinary.sessionStorageBindings.isEmpty && ordinary.ignoredCommands[19] == 2,
        "ordinary address import retains its existing metadata-only contract")
  let imported = try ChromiumSessionImport.parse(data, sourceID: "owned-source", includeStorageBindings: true)
  check(imported.tabs == ordinary.tabs && imported.sessionStorageBindings == [imported.tabs[0].id:a, imported.tabs[1].id:b],
        "storage mode uses the same replayed identities for duplicate-origin tabs")
  check(imported.ignoredCommands[19] == nil, "decoded namespace associations are not counted as ignored")
  let updated = try ChromiumSessionImport.parse(SessionImportFixture.file(tabs + binding(11,a) + binding(11,b)), sourceID: "owned-source", includeStorageBindings: true)
  check(updated.sessionStorageBindings == [updated.tabs[0].id:b], "the last native association wins and missing bindings stay absent")
  let closed = try ChromiumSessionImport.parse(SessionImportFixture.file(tabs + binding(11,a) + binding(12,b) + SessionImportFixture.command(16,SessionImportFixture.int(11)+Data(repeating:0,count:12))), sourceID:"owned-source", includeStorageBindings:true)
  check(closed.tabs.count == 1 && closed.sessionStorageBindings == [closed.tabs[0].id:b], "closed source tabs cannot retain a transferred namespace binding")
  for invalid in ["", "../not-a-namespace", "11111111_2222_3333_4444_55555555555z", a+"x", "💥"] {
   let malformed=SessionImportFixture.file(tabs+binding(11,invalid))
   check(try ChromiumSessionImport.parse(malformed, sourceID:"owned-source").tabs.count == 2,
         "ordinary address import does not start interpreting unrelated namespace metadata")
   do { _ = try ChromiumSessionImport.parse(malformed,sourceID:"owned-source",includeStorageBindings:true);preconditionFailure("invalid namespace accepted") }
   catch { print("PASS strict storage transfer rejects an invalid namespace") }
  }
  let body=SessionImportFixture.int(11)+SessionImportFixture.string(a)
  for broken in [SessionImportFixture.command(19,body), SessionImportFixture.command(19,SessionImportFixture.int(Int32(body.count+4))+body), SessionImportFixture.command(19,SessionImportFixture.int(Int32(body.count+4))+body+Data(repeating:0,count:4))] {
   do { _ = try ChromiumSessionImport.parse(SessionImportFixture.file(tabs+broken),sourceID:"owned-source",includeStorageBindings:true);preconditionFailure("malformed Pickle accepted") }
   catch { print("PASS strict storage transfer rejects inconsistent Pickle framing") }
  }
 }
}
