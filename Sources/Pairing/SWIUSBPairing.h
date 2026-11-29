#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const SWIPairingErrorDomain;

typedef NS_ERROR_ENUM(SWIPairingErrorDomain, SWIPairingError) {
    /// No Sony camera was connected before the timeout.
    SWIPairingErrorTimedOut = 1,
    /// The camera is connected in a USB mode other than Mass Storage.
    SWIPairingErrorWrongUSBMode = 2,
    /// macOS did not hand the camera to this app.
    SWIPairingErrorAccessDenied = 3,
    /// The USB transfer failed.
    SWIPairingErrorTransferFailed = 4,
    /// The camera answered the pairing command with an error.
    SWIPairingErrorRejected = 5,
    SWIPairingErrorCancelled = 6,
};

/// Writes this Mac's PTP/IP identity to a Sony camera over USB, which the
/// camera's Send to Computer requires once.
///
/// The camera must be in USB Mass Storage mode. The write is Sony's vendor
/// SCSI command 0x7A over USB Mass Storage Bulk-Only Transport, reverse
/// engineered by Clemens Fruhwirth (2016).
///
/// On macOS 27, a user-space process can only reach a mass storage interface
/// through AccessoryAccess. The system lists connected USB accessories in a
/// menu bar menu, and a listener receives the camera only after the user
/// chooses "Use with <app name>" there.
@interface SWIUSBPairing : NSObject

/// Waits for a Sony camera and writes `guid` (16 bytes) and `name` (up to 7
/// ASCII characters) to it. `status` and `completion` run on the main queue.
- (void)startWithGUID:(NSData *)guid
                 name:(NSString *)name
              timeout:(NSTimeInterval)timeout
               status:(void (^)(NSString *message))status
           completion:(void (^)(NSString *_Nullable cameraName, NSError *_Nullable error))completion;

- (void)cancel;

@end

NS_ASSUME_NONNULL_END
