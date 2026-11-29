#import "SWIUSBPairing.h"

#import <AccessoryAccess/AccessoryAccess.h>
#import <IOKit/IOKitLib.h>
#import <IOUSBHost/IOUSBHost.h>

NSErrorDomain const SWIPairingErrorDomain = @"SWIPairingErrorDomain";

static const uint16_t kSonyVendorID = 0x054C;
static const uint8_t kMassStorageClass = 0x08;
static const NSUInteger kPayloadSize = 8192;
static const NSUInteger kCBWSize = 31;
static const NSUInteger kCSWSize = 13;

static NSError *PairingError(SWIPairingError code, NSString *message)
{
    return [NSError errorWithDomain:SWIPairingErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

/// Bulk-Only Transport over one mass storage interface.
@interface SWIBulkOnlyTransport : NSObject
@property (nonatomic, readonly) IOUSBHostInterface *interface;
@property (nonatomic, readonly) IOUSBHostPipe *inPipe;
@property (nonatomic, readonly) IOUSBHostPipe *outPipe;
@end

@implementation SWIBulkOnlyTransport

- (nullable instancetype)initWithInterface:(IOUSBHostInterface *)interface error:(NSError **)error
{
    if ((self = [super init])) {
        _interface = interface;
        const IOUSBConfigurationDescriptor *configuration = interface.configurationDescriptor;
        const IOUSBInterfaceDescriptor *descriptor = interface.interfaceDescriptor;
        const IOUSBEndpointDescriptor *endpoint = NULL;
        uint8_t inAddress = 0, outAddress = 0;
        while ((endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor, (const IOUSBDescriptorHeader *)endpoint)) != NULL) {
            if ((endpoint->bmAttributes & 0x03) != 0x02) {
                continue; // bulk endpoints only
            }
            if (endpoint->bEndpointAddress & 0x80) {
                if (!inAddress) inAddress = endpoint->bEndpointAddress;
            } else {
                if (!outAddress) outAddress = endpoint->bEndpointAddress;
            }
        }
        if (!inAddress || !outAddress) {
            if (error) *error = PairingError(SWIPairingErrorTransferFailed, @"The camera's USB interface has no bulk endpoints.");
            return nil;
        }
        _inPipe = [interface copyPipeWithAddress:inAddress error:error];
        _outPipe = _inPipe ? [interface copyPipeWithAddress:outAddress error:error] : nil;
        if (!_inPipe || !_outPipe) {
            return nil;
        }
    }
    return self;
}

- (BOOL)transfer:(NSMutableData *)data onPipe:(IOUSBHostPipe *)pipe transferred:(NSUInteger *)transferred error:(NSError **)error
{
    NSUInteger count = 0;
    NSError *localError = nil;
    BOOL ok = [pipe sendIORequestWithData:data bytesTransferred:&count completionTimeout:5.0 error:&localError];
    // kUSBHostReturnPipeStalled: clear the stall once and retry.
    if (!ok && (uint32_t)localError.code == 0xE0005000u) {
        [pipe clearStallWithError:nil];
        localError = nil;
        ok = [pipe sendIORequestWithData:data bytesTransferred:&count completionTimeout:5.0 error:&localError];
    }
    if (transferred) *transferred = count;
    if (!ok && error) *error = localError;
    return ok;
}

/// GET MAX LUN (class request 0xFE). A stall means a single LUN 0.
- (uint8_t)maxLUN
{
    IOUSBDeviceRequest request = {
        .bmRequestType = 0xA1,
        .bRequest = 0xFE,
        .wValue = 0,
        .wIndex = self.interface.interfaceDescriptor->bInterfaceNumber,
        .wLength = 1,
    };
    NSMutableData *data = [NSMutableData dataWithLength:1];
    NSUInteger count = 0;
    if ([self.interface sendDeviceRequest:request data:data bytesTransferred:&count completionTimeout:2.0 error:nil] && count == 1) {
        return ((const uint8_t *)data.bytes)[0];
    }
    return 0;
}

static NSMutableData *CommandBlockWrapper(uint32_t tag, uint32_t length, uint8_t flags, uint8_t lun, const uint8_t *cdb, uint8_t cdbLength)
{
    NSMutableData *wrapper = [NSMutableData dataWithLength:kCBWSize];
    uint8_t *bytes = wrapper.mutableBytes;
    memcpy(bytes, "USBC", 4);
    OSWriteLittleInt32(bytes, 4, tag);
    OSWriteLittleInt32(bytes, 8, length);
    bytes[12] = flags;
    bytes[13] = lun;
    bytes[14] = cdbLength;
    memcpy(bytes + 15, cdb, cdbLength);
    return wrapper;
}

/// Returns the CSW status byte, or -1 if no valid status arrived.
- (int)readStatusForTag:(uint32_t)tag
{
    NSMutableData *status = [NSMutableData dataWithLength:kCSWSize];
    NSUInteger count = 0;
    if (![self transfer:status onPipe:self.inPipe transferred:&count error:nil]) {
        return -1;
    }
    const uint8_t *bytes = status.bytes;
    if (count != kCSWSize || memcmp(bytes, "USBS", 4) != 0 || OSReadLittleInt32(bytes, 4) != tag) {
        return -1;
    }
    return bytes[12];
}

/// Sends Sony's set-GUID command: CDB 7A 04, then an 8192-byte payload with the
/// host name in UTF-16LE at offset 17 and the two 8-byte GUID halves at 181 and 189.
- (BOOL)writeGUID:(NSData *)guid name:(NSString *)name error:(NSError **)error
{
    uint8_t lun = [self maxLUN];
    NSMutableData *payload = [NSMutableData dataWithLength:kPayloadSize];
    uint8_t *bytes = payload.mutableBytes;
    const uint8_t magic1[5] = {0x25, 0x01, 0x00, 0x00, 0x08};
    const uint8_t magic2[4] = {0x10, 0x00, 0x00, 0x00};
    memcpy(bytes, magic1, sizeof(magic1));
    NSData *ascii = [name dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:YES];
    const uint8_t *nameBytes = ascii.bytes;
    for (NSUInteger index = 0; index < MIN(ascii.length, (NSUInteger)7); index++) {
        bytes[17 + 2 * index] = nameBytes[index];
    }
    memcpy(bytes + 177, magic2, sizeof(magic2));
    memcpy(bytes + 181, guid.bytes, 16);

    const uint8_t cdb[9] = {0x7A, 0x04, 0, 0, 0, 0, 0, 0, 0};
    const uint32_t tag = 1;
    NSError *localError = nil;
    NSUInteger count = 0;
    if (![self transfer:CommandBlockWrapper(tag, (uint32_t)kPayloadSize, 0x00, lun, cdb, sizeof(cdb)) onPipe:self.outPipe transferred:NULL error:&localError]
        || ![self transfer:payload onPipe:self.outPipe transferred:&count error:&localError]) {
        if (error) *error = PairingError(SWIPairingErrorTransferFailed, [NSString stringWithFormat:@"The USB transfer to the camera failed (%@).", localError.localizedDescription ?: @"unknown error"]);
        return NO;
    }
    if (count != kPayloadSize) {
        if (error) *error = PairingError(SWIPairingErrorTransferFailed, @"The camera accepted only part of the pairing data.");
        return NO;
    }
    int status = [self readStatusForTag:tag];
    if (status > 0) {
        if (error) *error = PairingError(SWIPairingErrorRejected, @"The camera rejected the pairing command. Check that USB Connection is set to Mass Storage and try again.");
        return NO;
    }
    // A missing status was optional in the original tool; the write itself succeeded.
    return YES;
}

@end

API_AVAILABLE(macos(27.0))
@interface SWIUSBPairing () <AAUSBAccessoryListener>
@property (nonatomic, copy) NSData *guid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) void (^status)(NSString *);
@property (nonatomic, copy, nullable) void (^completion)(NSString *_Nullable, NSError *_Nullable);
@property (nonatomic) dispatch_queue_t queue;
@property (atomic) BOOL busy;
@property (atomic) BOOL finished;
@property (atomic) BOOL registered;
@end

@implementation SWIUSBPairing

- (instancetype)init
{
    if ((self = [super init])) {
        _queue = dispatch_queue_create("SonyWiFiImport.USBPairing", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)startWithGUID:(NSData *)guid
                 name:(NSString *)name
              timeout:(NSTimeInterval)timeout
               status:(void (^)(NSString *))status
           completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion
{
    NSParameterAssert(guid.length == 16);
    self.guid = guid;
    self.name = name;
    self.status = status;
    self.completion = completion;
    self.finished = NO;
    self.busy = NO;

    // An empty criteria list matches every accessory; Sony cameras are picked
    // out by vendor ID below. A vendor-ID device matching dictionary did not
    // match the camera on macOS 27.2.
    [[AAUSBAccessoryManager sharedManager] registerListener:self withMatchingCriteria:@[]
        completionHandler:^(NSArray<AAUSBAccessory *> *accessories, NSError *error) {
            if (error) {
                [self finishWithCameraName:nil error:PairingError(SWIPairingErrorAccessDenied,
                    [NSString stringWithFormat:@"macOS did not allow USB access (%@).", error.localizedDescription])];
                return;
            }
            self.registered = YES;
            [self report:@"Waiting for the camera. Connect it by USB, then choose it in the menu bar's accessories menu and select Use with Sony Wi-Fi Import."];
            for (AAUSBAccessory *accessory in accessories) {
                [self usbAccessoryDidConnect:accessory];
            }
        }];

    __weak SWIUSBPairing *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)), self.queue, ^{
        SWIUSBPairing *strongSelf = weakSelf;
        if (strongSelf && !strongSelf.busy) {
            [strongSelf finishWithCameraName:nil error:PairingError(SWIPairingErrorTimedOut,
                @"No camera was handed to the app. Connect the camera by USB in Mass Storage mode, then choose it in the menu bar's accessories menu and select Use with Sony Wi-Fi Import.")];
        }
    });
}

- (void)cancel
{
    [self finishWithCameraName:nil error:PairingError(SWIPairingErrorCancelled, @"Pairing was cancelled.")];
}

- (void)usbAccessoryDidConnect:(AAUSBAccessory *)accessory
{
    const IOUSBDeviceDescriptor *device = accessory.deviceDescriptorData.bytes;
    if (accessory.deviceDescriptorData.length < sizeof(IOUSBDeviceDescriptor) || OSSwapLittleToHostInt16(device->idVendor) != kSonyVendorID) {
        return;
    }
    dispatch_async(self.queue, ^{
        if (self.finished || self.busy) {
            return;
        }
        if (accessory.configurationDescriptorData && ![self hasMassStorageInterface:accessory.configurationDescriptorData]) {
            [self finishWithCameraName:nil error:PairingError(SWIPairingErrorWrongUSBMode,
                @"The camera is connected in another USB mode. On the camera, set Setup › USB Connection to Mass Storage, then reconnect it.")];
            return;
        }
        self.busy = YES;
        [self report:@"Camera connected. Writing this Mac's pairing information…"];
        [accessory openWithServiceQueue:nil completionHandler:^(IOUSBHostDevice *hostDevice, NSError *error) {
            dispatch_async(self.queue, ^{
                if (!hostDevice) {
                    [self finishWithCameraName:nil error:PairingError(SWIPairingErrorAccessDenied,
                        [NSString stringWithFormat:@"macOS did not hand over the camera (%@). Close other apps that use it and try again.", error.localizedDescription])];
                    return;
                }
                NSError *pairError = nil;
                NSString *cameraName = [self pairDevice:hostDevice error:&pairError];
                [accessory closeWithCompletionHandler:^(NSError *closeError) {
                    (void)closeError;
                    [self finishWithCameraName:cameraName error:cameraName ? nil : pairError];
                }];
            });
        }];
    });
}

- (BOOL)hasMassStorageInterface:(NSData *)configurationData
{
    const IOUSBConfigurationDescriptor *configuration = configurationData.bytes;
    const IOUSBInterfaceDescriptor *interface = NULL;
    while ((interface = IOUSBGetNextInterfaceDescriptor(configuration, (const IOUSBDescriptorHeader *)interface)) != NULL) {
        if (interface->bInterfaceClass == kMassStorageClass) {
            return YES;
        }
    }
    return NO;
}

/// Returns the camera's product name on success.
- (nullable NSString *)pairDevice:(IOUSBHostDevice *)device error:(NSError **)error
{
    if (device.configurationDescriptor == NULL) {
        NSError *configureError = nil;
        if (![device configureWithValue:1 matchInterfaces:NO error:&configureError]) {
            if (error) *error = PairingError(SWIPairingErrorTransferFailed,
                [NSString stringWithFormat:@"Could not configure the camera's USB connection (%@).", configureError.localizedDescription]);
            return nil;
        }
    }

    // The interface objects appear asynchronously after configuration.
    IOUSBHostInterface *interface = nil;
    NSError *openError = nil;
    for (int attempt = 0; attempt < 20 && !interface; attempt++) {
        io_service_t service = [self copyMassStorageInterfaceOfDevice:device.ioService];
        if (service != IO_OBJECT_NULL) {
            interface = [[IOUSBHostInterface alloc] initWithIOService:service options:IOUSBHostObjectInitOptionsNone queue:nil error:&openError interestHandler:nil];
            IOObjectRelease(service);
        }
        if (!interface) {
            usleep(250 * 1000);
        }
    }
    if (!interface) {
        if (error) *error = PairingError(SWIPairingErrorWrongUSBMode,
            [NSString stringWithFormat:@"Could not open the camera's mass storage interface (%@). Check that USB Connection is set to Mass Storage.", openError.localizedDescription ?: @"not found"]);
        return nil;
    }

    NSString *product = [self productNameOfDevice:device.ioService];
    SWIBulkOnlyTransport *transport = [[SWIBulkOnlyTransport alloc] initWithInterface:interface error:error];
    BOOL ok = transport && [transport writeGUID:self.guid name:self.name error:error];
    [interface destroy];
    return ok ? (product ?: @"Sony camera") : nil;
}

- (io_service_t)copyMassStorageInterfaceOfDevice:(io_service_t)device
{
    io_iterator_t children = IO_OBJECT_NULL;
    if (IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) != KERN_SUCCESS) {
        return IO_OBJECT_NULL;
    }
    io_service_t found = IO_OBJECT_NULL;
    io_service_t child;
    while (found == IO_OBJECT_NULL && (child = IOIteratorNext(children)) != IO_OBJECT_NULL) {
        if (IOObjectConformsTo(child, "IOUSBHostInterface")) {
            CFTypeRef value = IORegistryEntryCreateCFProperty(child, CFSTR("bInterfaceClass"), kCFAllocatorDefault, 0);
            if (value) {
                if ([(__bridge id)value isKindOfClass:[NSNumber class]] && [(__bridge NSNumber *)value intValue] == kMassStorageClass) {
                    found = child;
                }
                CFRelease(value);
            }
        }
        if (found != child) {
            IOObjectRelease(child);
        }
    }
    IOObjectRelease(children);
    return found;
}

- (nullable NSString *)productNameOfDevice:(io_service_t)device
{
    CFTypeRef value = IORegistryEntryCreateCFProperty(device, CFSTR("kUSBProductString"), kCFAllocatorDefault, 0);
    if (!value) {
        value = IORegistryEntryCreateCFProperty(device, CFSTR("USB Product Name"), kCFAllocatorDefault, 0);
    }
    id object = CFBridgingRelease(value);
    NSString *name = [object isKindOfClass:[NSString class]] ? object : nil;
    return name.length ? name : nil;
}

- (void)report:(NSString *)message
{
    void (^status)(NSString *) = self.status;
    if (status) {
        dispatch_async(dispatch_get_main_queue(), ^{ status(message); });
    }
}

- (void)finishWithCameraName:(nullable NSString *)cameraName error:(nullable NSError *)error
{
    @synchronized(self) {
        if (self.finished) {
            return;
        }
        self.finished = YES;
    }
    if (self.registered) {
        self.registered = NO;
        [[AAUSBAccessoryManager sharedManager] unregisterListener:self completionHandler:^{}];
    }
    void (^completion)(NSString *, NSError *) = self.completion;
    self.completion = nil;
    self.status = nil;
    if (completion) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(cameraName, error); });
    }
}

@end
