#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <unistd.h>
#include <signal.h>
#include "Engine.h"
#include "SafeStorage.h"

namespace {
NSString *Identity() { return NSBundle.mainBundle.bundleIdentifier; }
NSData *CodeHash(SecStaticCodeRef code) {
 CFDictionaryRef info = nullptr;
 if (SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info)) return nil;
 NSDictionary *dictionary = CFBridgingRelease(info);
 id hash = dictionary[(__bridge id)kSecCodeInfoUnique];
 return [hash isKindOfClass:NSData.class] ? hash : nil;
}
NSString *Hex(NSData *data) {
 NSMutableString *text = [NSMutableString string];
 for (NSUInteger i = 0; i < data.length; ++i) [text appendFormat:@"%02x", ((const uint8_t *)data.bytes)[i]];
 return text;
}
NSString *OwnHash() {
 SecCodeRef code = nullptr;
 if (SecCodeCopySelf(kSecCSDefaultFlags, &code)) return nil;
 NSString *hash = Hex(CodeHash(code)); CFRelease(code);
 return hash.length ? hash : nil;
}
SecRequirementRef OwnRequirement() {
 SecCodeRef code = nullptr; SecRequirementRef requirement = nullptr;
 if (!SecCodeCopySelf(kSecCSDefaultFlags, &code)) {
  SecCodeCopyDesignatedRequirement(code, kSecCSDefaultFlags, &requirement); CFRelease(code);
 }
 return requirement;
}
NSDictionary *Query() {
 return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
          (__bridge id)kSecAttrService: TAStorageService(), (__bridge id)kSecAttrAccount: Identity()};
}
OSStatus ReadKey(NSData **key) {
 NSMutableDictionary *query = [Query() mutableCopy]; query[(__bridge id)kSecReturnData] = @YES;
 CFTypeRef data = nullptr; OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &data);
 if (!status) *key = CFBridgingRelease(data);
 return status;
}
OSStatus AddKey(NSData *key) {
 NSMutableDictionary *item = [Query() mutableCopy]; item[(__bridge id)kSecValueData] = key;
 return SecItemAdd((__bridge CFDictionaryRef)item, nullptr);
}
NSString *StorageMarkerPath(NSString *directory) { return [directory stringByAppendingPathComponent:@"storage-version.json"]; }
OSStatus SaveStorageMarkerPath(NSString *directory) {
 NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"service": TAStorageService()} options:0 error:nil];
 NSError *error = nil;
 if (![data writeToFile:StorageMarkerPath(directory) options:NSDataWritingAtomic error:&error]) return errSecIO;
 [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:StorageMarkerPath(directory) error:nil];
 return noErr;
}
OSStatus CheckPeer(pid_t pid, SecRequirementRef requirement, NSData *expectedHash) {
 SecCodeRef peer = nullptr;
 NSDictionary *attributes = @{(__bridge id)kSecGuestAttributePid: @(pid)};
 OSStatus status = SecCodeCopyGuestWithAttributes(nullptr, (__bridge CFDictionaryRef)attributes, kSecCSDefaultFlags, &peer);
 if (!status) status = SecCodeCheckValidity(peer, kSecCSDefaultFlags, requirement);
 if (!status && ![CodeHash(peer) isEqual:expectedHash]) status = errSecCSReqFailed;
 if (peer) CFRelease(peer);
 return status;
}
}

NSString *TAStorageService(void) {
 static NSString *service;
 static dispatch_once_t once;
 dispatch_once(&once, ^{ service = [NSString stringWithFormat:@"TAIGA %@ Storage v2 %@", Identity(), OwnHash() ?: @"invalid"]; });
 return service;
}

int TAStoragePrepare(NSString *directory) {
 if (!Identity().length || !OwnHash().length) return errSecCSUnsigned;
 NSString *marker = StorageMarkerPath(directory);
 NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:marker error:nil];
 if (attributes) {
  if (![attributes[NSFileType] isEqual:NSFileTypeRegular]) return errSecAuthFailed;
  NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:[NSURL fileURLWithPath:marker] error:nil];
  NSData *data = [file readDataUpToLength:4097 error:nil]; [file closeAndReturnError:nil];
  id stored = data.length && data.length <= 4096 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
  if (![stored isKindOfClass:NSDictionary.class] || ![stored[@"service"] isKindOfClass:NSString.class] ||
      ![stored[@"service"] isEqualToString:TAStorageService()]) return errSecAuthFailed;
 }
 NSData *key = nil; OSStatus status = ReadKey(&key);
 if (status == errSecItemNotFound) {
  // An updated binary must receive the existing key from its signed predecessor.
  // Never silently replace the encryption key of an existing profile.
  if ([[NSFileManager defaultManager] fileExistsAtPath:StorageMarkerPath(directory)]) return errSecAuthFailed;
  uint8_t random[16]; status = SecRandomCopyBytes(kSecRandomDefault, sizeof(random), random);
  if (!status) {
   key = [[[NSData dataWithBytes:random length:sizeof(random)] base64EncodedStringWithOptions:0] dataUsingEncoding:NSUTF8StringEncoding];
   status = AddKey(key);
  }
  memset(random, 0, sizeof(random));
 }
 if (status) return status;
 if (!key.length) return errSecDecode;
 return SaveStorageMarkerPath(directory);
}

bool TAStorageAcceptTransfer(int argc, char **argv, NSString *directory, int *exitCode) {
 if (argc < 2 || strcmp(argv[1], "--taiga-accept-storage")) return false;
 *exitCode = 1;
 if (argc != 3 || !Identity().length) return true;
 SecRequirementRef requirement = OwnRequirement();
 if (!requirement) return true;
 // The signed predecessor supplies its exact hash; the matching certificate and
 // bundle identity are checked independently before a single key byte is read.
 SecCodeRef parent = nullptr;
 NSDictionary *attributes = @{(__bridge id)kSecGuestAttributePid: @(getppid())};
 OSStatus status = SecCodeCopyGuestWithAttributes(nullptr, (__bridge CFDictionaryRef)attributes, kSecCSDefaultFlags, &parent);
 if (!status) status = SecCodeCheckValidity(parent, kSecCSDefaultFlags, requirement);
 if (!status && ![Hex(CodeHash(parent)) isEqualToString:@(argv[2])]) status = errSecCSReqFailed;
 if (parent) CFRelease(parent); CFRelease(requirement);
 if (status) return true;
 uint8_t bytes[129]; size_t length = 0;
 while (length < sizeof(bytes)) {
  ssize_t received = read(STDIN_FILENO, bytes + length, sizeof(bytes) - length);
  if (received <= 0) break; length += received;
 }
 if (length < 16 || length > 128) { memset(bytes, 0, sizeof(bytes)); return true; }
 NSData *key = [NSData dataWithBytes:bytes length:length]; memset(bytes, 0, sizeof(bytes));
 status = AddKey(key);
 if (status == errSecDuplicateItem) {
  NSData *existing = nil; status = ReadKey(&existing);
  if (!status && ![existing isEqual:key]) status = errSecDuplicateItem;
 }
 if (!status) status = SaveStorageMarkerPath(directory);
 *exitCode = status ? 1 : 0;
 return true;
}

int TAEngineAuthorizeUpdate(const char *path) {
 @autoreleasepool {
  if (!path || !*path) return errSecParam;
  SecRequirementRef requirement = OwnRequirement();
  if (!requirement) return errSecCSUnsigned;
  SecStaticCodeRef candidate = nullptr;
  NSURL *url = [NSURL fileURLWithPath:@(path) isDirectory:YES];
  OSStatus status = SecStaticCodeCreateWithPath((__bridge CFURLRef)url, kSecCSDefaultFlags, &candidate);
  if (!status) status = SecStaticCodeCheckValidity(candidate, kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures, requirement);
  NSData *hash = !status ? CodeHash(candidate) : nil;
  if (candidate) CFRelease(candidate);
  if (status || !hash.length) { CFRelease(requirement); return status ?: errSecCSUnsigned; }
  NSData *key = nil; status = ReadKey(&key);
  if (status) { CFRelease(requirement); return status; }
  // NSBundle caches Info.plist by path, which can describe the previous build
  // after a developer replaces a staging bundle at that same path.
  NSData *plistData = [NSData dataWithContentsOfURL:[url URLByAppendingPathComponent:@"Contents/Info.plist"]];
  id info = plistData ? [NSPropertyListSerialization propertyListWithData:plistData options:0 format:nil error:nil] : nil;
  NSString *executable = [info isKindOfClass:NSDictionary.class] ? info[@"CFBundleExecutable"] : nil;
  if (![executable isKindOfClass:NSString.class] || !executable.length || ![executable.lastPathComponent isEqualToString:executable] || [executable isEqualToString:@".."] || [info[@"TAIGAStorageTransferVersion"] intValue] != 1) { CFRelease(requirement); return errSecParam; }
  NSURL *executableURL = [url URLByAppendingPathComponent:[@"Contents/MacOS" stringByAppendingPathComponent:executable]];
  NSPipe *pipe = [NSPipe pipe]; NSTask *task = [NSTask new];
  dispatch_semaphore_t exited = dispatch_semaphore_create(0);
  task.terminationHandler = ^(NSTask *) { dispatch_semaphore_signal(exited); };
  task.executableURL = executableURL; task.arguments = @[@"--taiga-accept-storage", OwnHash()];
  task.standardInput = pipe; task.standardOutput = NSFileHandle.fileHandleWithNullDevice; task.standardError = NSFileHandle.fileHandleWithNullDevice;
  NSError *error = nil;
  if (![task launchAndReturnError:&error]) { CFRelease(requirement); return errSecIO; }
  status = CheckPeer(task.processIdentifier, requirement, hash); CFRelease(requirement);
  if (!status) {
   @try { [pipe.fileHandleForWriting writeData:key]; }
   @catch (NSException *) { status = errSecIO; }
  }
  [pipe.fileHandleForWriting closeFile];
  if (status && task.running) [task terminate];
  if (dispatch_semaphore_wait(exited, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC))) {
   if (task.running) [task terminate];
   if (dispatch_semaphore_wait(exited, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) && task.running) kill(task.processIdentifier, SIGKILL);
   return errSecNotAvailable;
  }
  return status ? status : (task.terminationStatus == 0 ? 0 : (int)errSecInternalComponent);
 }
}
