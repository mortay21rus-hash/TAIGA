#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include "SafeStorage.h"

static int failures = 0;
static void Check(bool condition, const char *message) {
 printf("%s %s\n", condition ? "PASS" : "FAIL", message);
 if (!condition) ++failures;
}

int main(int argc, char **argv) {
 @autoreleasepool {
  if (argc != 2 || ![NSBundle.mainBundle.bundleIdentifier hasPrefix:@"app.taiga.qa.storage-owner"])
   return 2;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  SecKeychainSetUserInteractionAllowed(false);
#pragma clang diagnostic pop
  NSString *root = @(argv[1]);
  NSFileManager *files = NSFileManager.defaultManager;
  NSString *own = [root stringByAppendingPathComponent:@"own"];
  [files createDirectoryAtPath:own withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
  Check(TAStoragePrepare(own) == 0, "a new owned profile creates its real signed storage key");
  Check(TAStoragePrepare(own) == 0, "the same owner reopens its profile");
  NSString *foreign = [root stringByAppendingPathComponent:@"foreign"];
  [files createDirectoryAtPath:foreign withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
  NSString *marker = [foreign stringByAppendingPathComponent:@"storage-version.json"];
  NSString *service = [NSString stringWithFormat:@"TAIGA %@ Storage v2 0000000000000000000000000000000000000000", NSBundle.mainBundle.bundleIdentifier];
  NSData *before = [NSJSONSerialization dataWithJSONObject:@{@"service": service} options:0 error:nil];
  [before writeToFile:marker atomically:YES];
  NSString *sentinel = [foreign stringByAppendingPathComponent:@"owned-sentinel"];
  [@"preserve-owned-data" writeToFile:sentinel atomically:YES encoding:NSUTF8StringEncoding error:nil];
  Check(TAStoragePrepare(foreign) != 0, "an already initialized binary rejects a different signed owner");
  Check([[NSData dataWithContentsOfFile:marker] isEqual:before], "rejection preserves the original owner marker byte for byte");
  Check([[NSString stringWithContentsOfFile:sentinel encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"preserve-owned-data"], "rejection preserves existing profile material");
  for (NSString *bad in @[@"{}", @"{\"service\":true}", @"not-json"]) {
   NSData *bytes = [bad dataUsingEncoding:NSUTF8StringEncoding];
   [bytes writeToFile:marker atomically:YES];
   Check(TAStoragePrepare(foreign) != 0, "malformed ownership metadata cannot adopt an existing key");
   Check([[NSData dataWithContentsOfFile:marker] isEqual:bytes], "invalid ownership metadata is never rewritten on rejection");
  }
  NSDictionary *query = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
                         (__bridge id)kSecAttrService:TAStorageService(),
                         (__bridge id)kSecAttrAccount:NSBundle.mainBundle.bundleIdentifier};
  OSStatus removed = SecItemDelete((__bridge CFDictionaryRef)query);
  Check(removed == errSecSuccess || removed == errSecItemNotFound, "only this fixture's generated key is removed");
  return failures ? 1 : 0;
 }
}
