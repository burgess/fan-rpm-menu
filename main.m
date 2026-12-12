#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>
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
static NSString *const SMCErrorDomain = @"FanRPMMenu.SMC";

typedef NS_ENUM(NSInteger, SMCReaderErrorCode) {
    SMCReaderErrorServiceNotFound = 1,
    SMCReaderErrorOpenFailed,
    SMCReaderErrorCallFailed,
    SMCReaderErrorCommandFailed,
    SMCReaderErrorInvalidKey,
    SMCReaderErrorUnexpectedDataLength,
    SMCReaderErrorFanCountDecodeFailed,
    SMCReaderErrorNoFanDetected,
    SMCReaderErrorUnexpectedFanCount,
    SMCReaderErrorFanSpeedDecodeFailed,
};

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
    return [NSError errorWithDomain:SMCErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (BOOL)open:(NSError **)error {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                        IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) {
        if (error) *error = [self errorWithMessage:L(@"AppleSMC service not found")
                                           code:SMCReaderErrorServiceNotFound];
        return NO;
    }

    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &_connection);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) {
        if (error) {
            *error = [self errorWithMessage:[NSString stringWithFormat:L(@"Unable to open AppleSMC (0x%x)"), kr]
                                       code:SMCReaderErrorOpenFailed];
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
                                       code:SMCReaderErrorCallFailed];
        }
        return NO;
    }
    if (output->result != 0) {
        if (error) {
            *error = [self errorWithMessage:[NSString stringWithFormat:L(@"SMC returned error 0x%02x"), output->result]
                                       code:SMCReaderErrorCommandFailed];
        }
        return NO;
    }
    return YES;
}

- (BOOL)readKey:(NSString *)key value:(SMCValue *)value error:(NSError **)error {
    UInt32 keyCode = FourCC(key);
    if (keyCode == 0) {
        if (error) *error = [self errorWithMessage:L(@"Invalid SMC key")
                                           code:SMCReaderErrorInvalidKey];
        return NO;
    }

    SMCKeyData input = {0};
    SMCKeyData output = {0};
    input.key = keyCode;
    input.data8 = kSMCReadKeyInfo;
    if (![self call:&input output:&output error:error]) return NO;
    if (output.keyInfo.dataSize > 32) {
        if (error) *error = [self errorWithMessage:L(@"Unexpected SMC data length")
                                           code:SMCReaderErrorUnexpectedDataLength];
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
    if (!fanCountNumber) {
        if (error) *error = [self errorWithMessage:L(@"Unable to decode fan count")
                                           code:SMCReaderErrorFanCountDecodeFailed];
        return nil;
    }
    NSUInteger fanCount = fanCountNumber.unsignedIntegerValue;
    if (fanCount == 0) {
        if (error) *error = [self errorWithMessage:L(@"No fan detected")
                                           code:SMCReaderErrorNoFanDetected];
        return nil;
    }
    if (fanCount > 8) {
        if (error) *error = [self errorWithMessage:L(@"Unexpected fan count")
                                           code:SMCReaderErrorUnexpectedFanCount];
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
            if (error) *error = [self errorWithMessage:L(@"Unable to decode fan speed")
                                               code:SMCReaderErrorFanSpeedDecodeFailed];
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
@property(nonatomic, strong) NSMutableArray<NSMenuItem *> *fanItems;
@property(nonatomic, strong) NSMenuItem *stateItem;
@property(nonatomic, strong) NSMenuItem *refreshItem;
@property(nonatomic, strong) NSMenuItem *refreshSeparator;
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

- (NSFont *)standardStatusFont {
    NSFont *base = [NSFont menuBarFontOfSize:11.0];
    NSDictionary *numberFeature = @{
        NSFontFeatureTypeIdentifierKey: @(kNumberSpacingType),
        NSFontFeatureSelectorIdentifierKey: @(kMonospacedNumbersSelector)
    };
    NSFontDescriptor *descriptor = [base.fontDescriptor fontDescriptorByAddingAttributes:@{
        NSFontFeatureSettingsAttribute: @[numberFeature]
    }];
    return [NSFont fontWithDescriptor:descriptor size:base.pointSize] ?: base;
}

- (NSString *)fixedWidthStatusText:(NSString *)text {
    NSMutableString *padded = [text mutableCopy];
    while (padded.length < 4) [padded insertString:@"\u2007" atIndex:0];
    return padded;
}

- (void)setSingleLineStatusTitle:(NSString *)title {
    self.statusItem.length = 48.0;
    self.statusItem.button.font = [self standardStatusFont];
    self.statusItem.button.title = [self fixedWidthStatusText:title];
}

- (void)setStatusTitleForCompactParts:(NSArray<NSString *> *)parts {
    if (parts.count == 1) {
        [self setSingleLineStatusTitle:parts.firstObject];
        return;
    }

    if (parts.count > 2) {
        NSInteger fastest = 0;
        for (NSString *part in parts) fastest = MAX(fastest, part.integerValue);
        [self setSingleLineStatusTitle:[NSString stringWithFormat:@"%ld", (long)fastest]];
        return;
    }

    self.statusItem.length = 54.0;
    NSFont *stackedFont = [NSFont monospacedDigitSystemFontOfSize:8.5
                                                           weight:NSFontWeightRegular];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentRight;
    style.minimumLineHeight = stackedFont.pointSize;
    style.maximumLineHeight = stackedFont.pointSize;
    self.statusItem.button.attributedTitle = [[NSAttributedString alloc]
        initWithString:[parts componentsJoinedByString:@"\n"]
            attributes:@{
                NSFontAttributeName: stackedFont,
                NSParagraphStyleAttributeName: style,
                NSForegroundColorAttributeName: NSColor.labelColor
            }];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.sensorQueue = dispatch_queue_create("local.lzh.fanrpm-menu.sensor", DISPATCH_QUEUE_SERIAL);
    self.numberFormatter = [NSNumberFormatter new];
    self.numberFormatter.numberStyle = NSNumberFormatterDecimalStyle;
    self.numberFormatter.maximumFractionDigits = 0;
    self.timeFormatter = [NSDateFormatter new];
    self.timeFormatter.timeStyle = NSDateFormatterMediumStyle;
    self.timeFormatter.dateStyle = NSDateFormatterNoStyle;

    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:48.0];
    NSStatusBarButton *button = self.statusItem.button;
    button.font = [self standardStatusFont];
    button.imagePosition = NSImageRight;
    [button setAccessibilityLabel:L(@"Fan speed")];
    [button setAccessibilityHelp:L(@"Read-only monitoring. Click to open the menu.")];
    [self setStatusIconNamed:@"fan" description:L(@"Fan")];
    [self setSingleLineStatusTitle:@"…"];
    button.toolTip = L(@"Reading fan speed…");

    NSMenu *menu = [NSMenu new];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    self.fanItems = [NSMutableArray arrayWithCapacity:8];
    for (NSUInteger index = 0; index < 8; index++) {
        NSMenuItem *item = [self informationalItem:[NSString stringWithFormat:L(@"Fan %lu: Reading…"),
                                                   (unsigned long)index + 1]];
        item.hidden = index != 0;
        [self.fanItems addObject:item];
        [menu addItem:item];
    }
    self.stateItem = [self informationalItem:L(@"Monitoring only · Controlled by macOS")];
    [menu addItem:self.stateItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.refreshItem = [[NSMenuItem alloc] initWithTitle:L(@"Refresh Now")
                                                    action:@selector(refresh:)
                                             keyEquivalent:@"r"];
    self.refreshItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    self.refreshItem.target = self;
    self.refreshItem.hidden = YES;
    [menu addItem:self.refreshItem];
    self.refreshSeparator = [NSMenuItem separatorItem];
    self.refreshSeparator.hidden = YES;
    [menu addItem:self.refreshSeparator];

    self.loginItem = [[NSMenuItem alloc] initWithTitle:L(@"Open at Login")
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

    NSMenuItem *aboutItem = [[NSMenuItem alloc] initWithTitle:L(@"About Fan RPM")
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

- (NSString *)spokenDescriptionForSpeeds:(NSArray<NSNumber *> *)speeds {
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:speeds.count];
    for (NSUInteger index = 0; index < speeds.count; index++) {
        [parts addObject:[NSString stringWithFormat:L(@"Fan %lu, %@ revolutions per minute"),
                          (unsigned long)index + 1, [self formattedRPM:speeds[index]]]];
    }
    return [parts componentsJoinedByString:L(@"Spoken fan separator")];
}

- (void)refresh:(id)sender {
    if (self.refreshInFlight) return;
    self.refreshInFlight = YES;
    self.refreshItem.enabled = NO;
    BOOL announceResult = [sender isKindOfClass:NSMenuItem.class];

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
            if (announceResult) {
                NSString *announcement = speeds
                    ? [NSString stringWithFormat:L(@"Fan speed updated: %@"),
                                                 [self spokenDescriptionForSpeeds:speeds]]
                    : L(@"Unable to read fan speed");
                NSAccessibilityPostNotificationWithUserInfo(
                    self.statusItem.button,
                    NSAccessibilityAnnouncementRequestedNotification,
                    @{NSAccessibilityAnnouncementKey: announcement,
                      NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium)});
            }
        });
    });
}

- (void)updateDisplayWithSpeeds:(NSArray<NSNumber *> *)speeds error:(NSError *)error {
    if (!speeds) {
        BOOL noFan = [error.domain isEqualToString:SMCErrorDomain] &&
                     error.code == SMCReaderErrorNoFanDetected;
        [self setStatusIconNamed:noFan ? @"fan" : @"exclamationmark.triangle"
                     description:noFan ? L(@"Fan") : L(@"Read failed")];
        [self setSingleLineStatusTitle:@"—"];
        NSString *unavailable = noFan ? L(@"No supported fan detected") : L(@"Fan speed unavailable");
        self.statusItem.button.toolTip = noFan ? unavailable : (error.localizedDescription ?: unavailable);
        [self.statusItem.button setAccessibilityValue:unavailable];
        self.fanItems.firstObject.title = unavailable;
        self.fanItems.firstObject.hidden = NO;
        for (NSUInteger index = 1; index < self.fanItems.count; index++) self.fanItems[index].hidden = YES;
        self.stateItem.title = noFan
            ? L(@"This Mac may use a fanless design")
            : (self.lastSuccess
                ? [NSString stringWithFormat:L(@"Last successful read: %@"), [self.timeFormatter stringFromDate:self.lastSuccess]]
                : L(@"No successful read yet"));
        self.refreshItem.title = L(@"Try Again");
        self.refreshItem.enabled = YES;
        self.refreshItem.hidden = noFan;
        self.refreshSeparator.hidden = noFan;
        return;
    }

    [self setStatusIconNamed:@"fan" description:L(@"Fan")];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:speeds.count];
    NSMutableArray<NSString *> *compactParts = [NSMutableArray arrayWithCapacity:speeds.count];
    BOOL allStopped = YES;
    for (NSUInteger index = 0; index < self.fanItems.count; index++) {
        NSMenuItem *item = self.fanItems[index];
        if (index < speeds.count) {
            NSString *rpm = [self formattedRPM:speeds[index]];
            [parts addObject:rpm];
            NSString *compactRPM = [NSString stringWithFormat:@"%.0f", MAX(0.0, speeds[index].doubleValue)];
            [compactParts addObject:[self fixedWidthStatusText:compactRPM]];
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
    [self setStatusTitleForCompactParts:compactParts];
    self.statusItem.button.toolTip = [NSString stringWithFormat:L(@"Actual fan speed: %@ RPM (read-only)"), joined];
    [self.statusItem.button setAccessibilityValue:[self spokenDescriptionForSpeeds:speeds]];
    self.stateItem.title = allStopped
        ? L(@"Fan stopped · This can be normal at low load")
        : L(@"Monitoring only · Controlled by macOS");
    self.lastSuccess = [NSDate date];
    self.refreshItem.title = L(@"Refresh Now");
    self.refreshItem.enabled = YES;
    self.refreshItem.hidden = YES;
    self.refreshSeparator.hidden = YES;
}

- (void)menuWillOpen:(NSMenu *)menu {
    [self updateLoginItemState];
}

- (void)updateLoginItemState {
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    self.approvalItem.hidden = status != SMAppServiceStatusRequiresApproval;
    if (status == SMAppServiceStatusEnabled) {
        self.loginItem.enabled = YES;
        self.loginItem.state = NSControlStateValueOn;
        self.loginItem.title = L(@"Open at Login");
    } else if (status == SMAppServiceStatusRequiresApproval) {
        self.loginItem.enabled = YES;
        self.loginItem.state = NSControlStateValueMixed;
        self.loginItem.title = L(@"Open at Login — Approval Required");
    } else if (status == SMAppServiceStatusNotFound) {
        // The framework can temporarily fail to resolve locally built or moved
        // app bundles. Keep registration available so the user gets the real
        // error from registerAndReturnError: instead of a disabled menu item.
        self.loginItem.enabled = YES;
        self.loginItem.state = NSControlStateValueOff;
        self.loginItem.title = L(@"Open at Login");
    } else {
        self.loginItem.enabled = YES;
        self.loginItem.state = NSControlStateValueOff;
        self.loginItem.title = L(@"Open at Login");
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
    [SMAppService openSystemSettingsLoginItems];
}

- (void)showAbout:(id)sender {
    NSAlert *alert = [NSAlert new];
    NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    alert.messageText = [NSString stringWithFormat:@"Fan RPM %@", version];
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
