#import <Foundation/Foundation.h>
NSString *TAStorageService(void);
int TAStoragePrepare(NSString *directory);
bool TAStorageAcceptTransfer(int argc, char **argv, NSString *directory, int *exitCode);
