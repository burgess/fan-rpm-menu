#import <Cocoa/Cocoa.h>
#import <IOKit/IOKitLib.h>
#import <ServiceManagement/ServiceManagement.h>

static NSString *L(NSString *key) {
    return NSLocalizedString(key, nil);
}

typedef struct {
    UInt8 major;
    UInt8 minor;
    UInt8 build;
    UInt8 reserved;
    UInt16 release;
} SMCVersion;

typedef struct {
    UInt16 version;
    UInt16 length;
    UInt32 cpuPLimit;
    UInt32 gpuPLimit;
    UInt32 memPLimit;
} SMCPLimitData;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    UInt8 dataAttributes;
} SMCKeyInfoData;

typedef struct {
    UInt32 key;
    SMCVersion version;
    SMCPLimitData pLimitData;
    SMCKeyInfoData keyInfo;
    UInt8 result;
    UInt8 status;
    UInt8 data8;
    UInt32 data32;
    UInt8 bytes[32];
} SMCKeyData;

typedef struct {
    UInt32 dataSize;
    UInt32 dataType;
    UInt8 bytes[32];
} SMCValue;

static const UInt32 kSMCSelector = 2;
static const UInt8 kSMCReadBytes = 5;
static const UInt8 kSMCReadKeyInfo = 9;

static UInt32 FourCC(NSString *key) {
    NSData *data = [key dataUsingEncoding:NSASCIIStringEncoding];
    if (data.length != 4) return 0;
    const UInt8 *b = data.bytes;
    return ((UInt32)b[0] << 24) | ((UInt32)b[1] << 16) |
           ((UInt32)b[2] << 8) | (UInt32)b[3];
}

static NSString *FourCCString(UInt32 value) {
    UInt8 bytes[4] = {
        (UInt8)(value >> 24), (UInt8)(value >> 16),
        (UInt8)(value >> 8), (UInt8)value
    };
    return [[NSString alloc] initWithBytes:bytes length:4 encoding:NSASCIIStringEncoding];
}

@interface SMCReader : NSObject
@property(nonatomic, assign) io_connect_t connection;
- (BOOL)open:(NSError **)error;
- (BOOL)readKey:(NSString *)key value:(SMCValue *)value error:(NSError **)error;
- (NSNumber *)numberFromValue:(SMCValue)value;
- (NSArray<NSNumber *> *)fanSpeeds:(NSError **)error;
@end

@implementation SMCReader

- (NSError *)errorWithMessage:(NSString *)message code:(NSInteger)code {
    return [NSError errorWithDomain:@"FanRPMMenu.SMC"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (BOOL)open:(NSError **)error {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                        IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) {
        if (error) *error = [self errorWithMessage:L(@"AppleSMC service not found") code:1];
        return NO;
    }

    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &_connection);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) {
        if (error) {
            *error = [self errorWithMessage:[NSString stringWithFormat:L(@"Unable to open AppleSMC (0x%x)"), kr]
                                       code:kr];
        }
        return NO;
    }
    return YES;
}

- (BOOL)call:(SMCKeyData *)input output:(SMCKeyData *)output error:(NSError **)error {
    size_t outputSize = sizeof(SMCKeyData);
    memset(output, 0, sizeof(SMCKeyData));
    kern_return_t kr = IOConnectCallStructMethod(self.connection,
                                                  kSMCSelector,
                                                  input,
                                                  sizeof(SMCKeyData),
                                                  output,
                                                  &outputSize);
    if (kr != KERN_SUCCESS) {
        if (error) {
            *error = [self errorWithMessage:[NSString stringWithFormat:L(@"SMC read failed (0x%x)"), kr]
                                       code:kr];
        }
        return NO;
    }
    if (output->result != 0) {
        if (error) {
            *error = [self errorWithMessage:[NSString stringWithFormat:L(@"SMC returned error 0x%02x"), output->result]
                                       code:output->result];
        }
        return NO;
    }
    return YES;
}

- (BOOL)readKey:(NSString *)key value:(SMCValue *)value error:(NSError **)error {
    UInt32 keyCode = FourCC(key);
    if (keyCode == 0) {
        if (error) *error = [self errorWithMessage:L(@"Invalid SMC key") code:2];
        return NO;
    }

    SMCKeyData input = {0};
    SMCKeyData output = {0};
    input.key = keyCode;
    input.data8 = kSMCReadKeyInfo;
    if (![self call:&input output:&output error:error]) return NO;
    if (output.keyInfo.dataSize > 32) {
        if (error) *error = [self errorWithMessage:L(@"Unexpected SMC data length") code:3];
        return NO;
    }

    UInt32 dataSize = output.keyInfo.dataSize;
    UInt32 dataType = output.keyInfo.dataType;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = keyCode;
    input.keyInfo.dataSize = dataSize;
    input.data8 = kSMCReadBytes;
    if (![self call:&input output:&output error:error]) return NO;

    memset(value, 0, sizeof(SMCValue));
    value->dataSize = dataSize;
    value->dataType = dataType;
    memcpy(value->bytes, output.bytes, dataSize);
    return YES;
}

- (NSNumber *)numberFromValue:(SMCValue)value {
    NSString *type = FourCCString(value.dataType);
    if ([type isEqualToString:@"flt "] && value.dataSize >= 4) {
        UInt32 raw = 0;
        memcpy(&raw, value.bytes, sizeof(raw));
        raw = CFSwapInt32LittleToHost(raw);
        float number = 0;
        memcpy(&number, &raw, sizeof(number));
        return isfinite(number) ? @(number) : nil;
    }
    if ([type isEqualToString:@"fpe2"] && value.dataSize >= 2) {
        UInt16 raw = ((UInt16)value.bytes[0] << 8) | value.bytes[1];
        return @((double)raw / 4.0);
    }
    if ([type isEqualToString:@"ui8 "] && value.dataSize >= 1) {
        return @(value.bytes[0]);
    }
    if ([type isEqualToString:@"ui16"] && value.dataSize >= 2) {
        UInt16 raw = ((UInt16)value.bytes[0] << 8) | value.bytes[1];
        return @(raw);
    }
    return nil;
}

- (NSArray<NSNumber *> *)fanSpeeds:(NSError **)error {
    SMCValue fanCountValue = {0};
    if (![self readKey:@"FNum" value:&fanCountValue error:error]) return nil;
    NSNumber *fanCountNumber = [self numberFromValue:fanCountValue];
    NSUInteger fanCount = fanCountNumber.unsignedIntegerValue;
    if (fanCount == 0 || fanCount > 8) {
        if (error) *error = [self errorWithMessage:L(@"No fan detected") code:4];
        return nil;
    }

    NSMutableArray<NSNumber *> *speeds = [NSMutableArray arrayWithCapacity:fanCount];
    for (NSUInteger index = 0; index < fanCount; index++) {
        NSString *key = [NSString stringWithFormat:@"F%lXAc", (unsigned long)index];
        SMCValue value = {0};
        NSError *readError = nil;
        if (![self readKey:key value:&value error:&readError]) {
            if (error) *error = readError;
            return nil;
        }
        NSNumber *speed = [self numberFromValue:value];
        if (!speed) {
            if (error) *error = [self errorWithMessage:L(@"Unable to decode fan speed") code:5];
            return nil;
        }
        [speeds addObject:speed];
    }
    return speeds;
}

- (void)dealloc {
    if (_connection != IO_OBJECT_NULL) IOServiceClose(_connection);
}

@end

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(nonatomic, strong) NSStatusItem *statusItem;
@property(nonatomic, strong) NSMenuItem *headerItem;
@property(nonatomic, strong) NSMutableArray<NSMenuItem *> *fanItems;
@property(nonatomic, strong) NSMenuItem *stateItem;
@property(nonatomic, strong) NSMenuItem *updatedItem;
@property(nonatomic, strong) NSMenuItem *refreshItem;
@property(nonatomic, strong) NSMenuItem *loginItem;
@property(nonatomic, strong) NSMenuItem *approvalItem;
@property(nonatomic, strong) NSTimer *timer;
@property(nonatomic, strong) SMCReader *reader;
@property(nonatomic, strong) NSNumberFormatter *numberFormatter;
@property(nonatomic, strong) NSDateFormatter *timeFormatter;
@property(nonatomic, strong) NSDate *lastSuccess;
@property(nonatomic, assign) BOOL refreshInFlight;
@property(nonatomic, strong) dispatch_queue_t sensorQueue;
@end

@implementation AppDelegate

- (NSMenuItem *)informationalItem:(NSString *)title {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    item.enabled = NO;
    return item;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.sensorQueue = dispatch_queue_create("local.lzh.fanrpm-menu.sensor", DISPATCH_QUEUE_SERIAL);
    self.numberFormatter = [NSNumberFormatter new];
    self.numberFormatter.numberStyle = NSNumberFormatterDecimalStyle;
    self.numberFormatter.maximumFractionDigits = 0;
    self.timeFormatter = [NSDateFormatter new];
    self.timeFormatter.timeStyle = NSDateFormatterMediumStyle;
    self.timeFormatter.dateStyle = NSDateFormatterNoStyle;

    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = self.statusItem.button;
    button.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
    button.imagePosition = NSImageLeft;
    [button setAccessibilityLabel:L(@"Fan speed")];
    [button setAccessibilityHelp:L(@"Read-only monitoring. Click to open the menu.")];
    [self setStatusIconNamed:@"fan" description:L(@"Fan")];
    button.title = @"…";
    button.toolTip = L(@"Reading fan speed…");

    NSMenu *menu = [NSMenu new];
    menu.delegate = self;
    self.headerItem = [self informationalItem:L(@"Fan status")];
    [menu addItem:self.headerItem];

    self.fanItems = [NSMutableArray arrayWithCapacity:8];
    for (NSUInteger index = 0; index < 8; index++) {
        NSMenuItem *item = [self informationalItem:[NSString stringWithFormat:L(@"Fan %lu: Reading…"),
                                                   (unsigned long)index + 1]];
        item.hidden = index != 0;
        [self.fanItems addObject:item];
        [menu addItem:item];
    }
    self.stateItem = [self informationalItem:L(@"System controlled · This app never adjusts fans")];
    self.updatedItem = [self informationalItem:L(@"Reading…")];
    [menu addItem:self.stateItem];
    [menu addItem:self.updatedItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.refreshItem = [[NSMenuItem alloc] initWithTitle:L(@"Refresh Now")
                                                    action:@selector(refresh:)
                                             keyEquivalent:@"r"];
    self.refreshItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    self.refreshItem.target = self;
    [menu addItem:self.refreshItem];

    self.loginItem = [[NSMenuItem alloc] initWithTitle:L(@"Open Fan RPM at Login")
                                                  action:@selector(toggleLaunchAtLogin:)
                                           keyEquivalent:@""];
    self.loginItem.target = self;
    [menu addItem:self.loginItem];

    self.approvalItem = [[NSMenuItem alloc] initWithTitle:L(@"Open Login Items Settings…")
                                                     action:@selector(openLoginItemsSettings:)
                                              keyEquivalent:@""];
    self.approvalItem.target = self;
    self.approvalItem.hidden = YES;
    [menu addItem:self.approvalItem];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *aboutItem = [[NSMenuItem alloc] initWithTitle:L(@"About Fan RPM…")
                                                        action:@selector(showAbout:)
                                                 keyEquivalent:@""];
    aboutItem.target = self;
    [menu addItem:aboutItem];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:L(@"Quit Fan RPM")
                                                       action:@selector(terminate:)
                                                keyEquivalent:@"q"];
    quitItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [menu addItem:quitItem];
    self.statusItem.menu = menu;

    [self updateLoginItemState];
    [self refresh:nil];
    self.timer = [NSTimer timerWithTimeInterval:2.0
                                         target:self
                                       selector:@selector(refresh:)
                                       userInfo:nil
                                        repeats:YES];
    self.timer.tolerance = 0.3;
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)setStatusIconNamed:(NSString *)name description:(NSString *)description {
    NSImage *image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
    image.template = YES;
    self.statusItem.button.image = image;
}

- (NSString *)formattedRPM:(NSNumber *)speed {
    return [self.numberFormatter stringFromNumber:@(MAX(0.0, speed.doubleValue))] ?: @"0";
}

- (void)refresh:(id)sender {
    if (self.refreshInFlight) return;
    self.refreshInFlight = YES;
    self.refreshItem.title = L(@"Refreshing…");

    dispatch_async(self.sensorQueue, ^{
        NSError *error = nil;
        if (!self.reader) {
            SMCReader *reader = [SMCReader new];
            if ([reader open:&error]) self.reader = reader;
        }
        NSArray<NSNumber *> *speeds = error ? nil : [self.reader fanSpeeds:&error];
        if (error) self.reader = nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            self.refreshInFlight = NO;
            [self updateDisplayWithSpeeds:speeds error:error];
        });
    });
}

- (void)updateDisplayWithSpeeds:(NSArray<NSNumber *> *)speeds error:(NSError *)error {
    if (!speeds) {
        [self setStatusIconNamed:@"exclamationmark.triangle" description:L(@"Read failed")];
        self.statusItem.button.title = @"— RPM";
        self.statusItem.button.toolTip = L(@"Unable to read fan speed");
        [self.statusItem.button setAccessibilityValue:L(@"Unable to read fan speed")];
        self.fanItems.firstObject.title = L(@"Unable to read fan speed");
        self.fanItems.firstObject.hidden = NO;
        for (NSUInteger index = 1; index < self.fanItems.count; index++) self.fanItems[index].hidden = YES;
        self.stateItem.title = error.localizedDescription ?: L(@"Read failed. Try again.");
        self.updatedItem.title = self.lastSuccess
            ? [NSString stringWithFormat:L(@"Last successful read: %@"), [self.timeFormatter stringFromDate:self.lastSuccess]]
            : L(@"No successful read yet");
        self.refreshItem.title = L(@"Try Again");
        return;
    }

    [self setStatusIconNamed:@"fan" description:L(@"Fan")];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:speeds.count];
    NSMutableArray<NSString *> *spokenParts = [NSMutableArray arrayWithCapacity:speeds.count];
    BOOL allStopped = YES;
    for (NSUInteger index = 0; index < self.fanItems.count; index++) {
        NSMenuItem *item = self.fanItems[index];
        if (index < speeds.count) {
            NSString *rpm = [self formattedRPM:speeds[index]];
            [parts addObject:rpm];
            [spokenParts addObject:[NSString stringWithFormat:L(@"Fan %lu, %@ revolutions per minute"),
                                    (unsigned long)index + 1, rpm]];
            item.title = speeds.count == 1
                ? [NSString stringWithFormat:L(@"Fan: %@ RPM"), rpm]
                : [NSString stringWithFormat:L(@"Fan %lu: %@ RPM"), (unsigned long)index + 1, rpm];
            item.hidden = NO;
            if (speeds[index].doubleValue > 0.5) allStopped = NO;
        } else {
            item.hidden = YES;
        }
    }

    NSString *joined = [parts componentsJoinedByString:@" · "];
    self.statusItem.button.title = [NSString stringWithFormat:@"%@ RPM", joined];
    self.statusItem.button.toolTip = [NSString stringWithFormat:L(@"Actual fan speed: %@ RPM (read-only)"), joined];
    [self.statusItem.button setAccessibilityValue:[spokenParts componentsJoinedByString:@"；"]];
    self.stateItem.title = allStopped
        ? L(@"Fan stopped · This can be normal at low load")
        : L(@"Running · System controlled · This app never adjusts fans");
    self.lastSuccess = [NSDate date];
    self.updatedItem.title = [NSString stringWithFormat:L(@"Updated: %@"), [self.timeFormatter stringFromDate:self.lastSuccess]];
    self.refreshItem.title = L(@"Refresh Now");
}

- (void)menuWillOpen:(NSMenu *)menu {
    [self updateLoginItemState];
}

- (void)updateLoginItemState {
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    self.approvalItem.hidden = status != SMAppServiceStatusRequiresApproval;
    if (status == SMAppServiceStatusEnabled) {
        self.loginItem.state = NSControlStateValueOn;
        self.loginItem.title = L(@"Open Fan RPM at Login");
    } else if (status == SMAppServiceStatusRequiresApproval) {
        self.loginItem.state = NSControlStateValueMixed;
        self.loginItem.title = L(@"Open Fan RPM at Login (Approval Required)");
    } else {
        self.loginItem.state = NSControlStateValueOff;
        self.loginItem.title = L(@"Open Fan RPM at Login");
    }
}

- (void)toggleLaunchAtLogin:(id)sender {
    SMAppService *service = SMAppService.mainAppService;
    BOOL currentlyRegistered = service.status == SMAppServiceStatusEnabled ||
                               service.status == SMAppServiceStatusRequiresApproval;
    NSError *error = nil;
    BOOL success = currentlyRegistered
                       ? [service unregisterAndReturnError:&error]
                       : [service registerAndReturnError:&error];
    [self updateLoginItemState];

    if (!success) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = currentlyRegistered ? L(@"Unable to Disable Open at Login") : L(@"Unable to Enable Open at Login");
        alert.informativeText = error.localizedDescription ?: L(@"The system did not provide error details.");
        [alert addButtonWithTitle:L(@"OK")];
        [alert runModal];
    }
}

- (void)openLoginItemsSettings:(id)sender {
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.LoginItems-Settings.extension"];
    [[NSWorkspace sharedWorkspace] openURL:url];
}

- (void)showAbout:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Fan RPM 1.1";
    alert.informativeText = L(@"Displays actual fan speed in read-only mode and updates every 2 seconds.\nIt never controls the fan or changes the system thermal policy.");
    [alert addButtonWithTitle:L(@"OK")];
    [alert runModal];
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--once") == 0) {
            SMCReader *reader = [SMCReader new];
            NSError *error = nil;
            if (![reader open:&error]) {
                fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
                return 1;
            }
            NSArray<NSNumber *> *speeds = [reader fanSpeeds:&error];
            if (!speeds) {
                fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
                return 1;
            }
            NSMutableArray<NSString *> *values = [NSMutableArray array];
            for (NSNumber *speed in speeds) {
                [values addObject:[NSString stringWithFormat:@"%.0f", MAX(0.0, speed.doubleValue)]];
            }
            printf("%s RPM\n", [values componentsJoinedByString:@"/"].UTF8String);
            return 0;
        }

        if (argc == 2 && strcmp(argv[1], "--diagnose") == 0) {
            SMCReader *reader = [SMCReader new];
            NSError *error = nil;
            if (![reader open:&error]) {
                fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
                return 1;
            }
            NSArray<NSString *> *keys = @[@"FNum", @"F0Ac", @"F0Tg", @"F0Mn", @"F0Mx", @"F0Md"];
            for (NSString *key in keys) {
                SMCValue value = {0};
                NSError *readError = nil;
                if (![reader readKey:key value:&value error:&readError]) {
                    printf("%s: unavailable (%s)\n", key.UTF8String,
                           readError.localizedDescription.UTF8String);
                    continue;
                }
                NSNumber *number = [reader numberFromValue:value];
                NSMutableString *raw = [NSMutableString string];
                for (UInt32 i = 0; i < value.dataSize; i++) {
                    [raw appendFormat:@"%02x", value.bytes[i]];
                }
                printf("%s: type='%s' size=%u raw=%s value=%s\n",
                       key.UTF8String,
                       FourCCString(value.dataType).UTF8String,
                       value.dataSize,
                       raw.UTF8String,
                       number ? number.stringValue.UTF8String : "unparsed");
            }
            return 0;
        }

        NSApplication *application = [NSApplication sharedApplication];
        AppDelegate *delegate = [AppDelegate new];
        application.delegate = delegate;
        [application run];
    }
    return 0;
}
