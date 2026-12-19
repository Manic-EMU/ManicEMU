// SPDX-License-Identifier: MPL-2.0

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>

NS_ASSUME_NONNULL_BEGIN

// API classes are exported explicitly; the framework hides every other symbol.
#define CEMU_EXPORT __attribute__((visibility("default")))

/// Controller buttons. Raw values are the bit indices of the core's controller bridge.
/// Wiimote ports read X as button 1, Y as button 2 and ignore the shoulder, trigger and stick buttons.
typedef NS_ENUM(NSInteger, CemuButton) {
    CemuButtonA = 0,
    CemuButtonB = 1,
    CemuButtonX = 2,
    CemuButtonY = 3,
    CemuButtonL = 4,
    CemuButtonR = 5,
    CemuButtonZL = 6,
    CemuButtonZR = 7,
    CemuButtonMinus = 8,
    CemuButtonPlus = 9,
    CemuButtonStickL = 10,
    CemuButtonStickR = 11,
    CemuButtonUp = 16,
    CemuButtonDown = 17,
    CemuButtonLeft = 18,
    CemuButtonRight = 19,
};

/// Emulated controller on a port. Raw values match the core's EmulatedController::Type.
/// The GamePad takes one port at most; Pro, Classic and Wiimote share the remaining seven.
typedef NS_ENUM(NSInteger, CemuControllerType) {
    CemuControllerTypeGamePad = 0,
    CemuControllerTypePro = 1,
    CemuControllerTypeClassic = 2,
    CemuControllerTypeWiimote = 3,
};

/// PPC scheduling. Interpreter modes need no JIT; recompiler modes need `jitAvailable`.
typedef NS_ENUM(NSInteger, CemuCPUMode) {
    /// One host thread round-robins the three Espresso cores.
    CemuCPUModeSingleCoreInterpreter = 0,
    /// Two host threads: one runs the main core 1, the other alternates cores 0 and 2. Default.
    CemuCPUModeTwoCoreInterpreter = 1,
    /// One host thread per Espresso core. Fastest on devices with spare performance cores.
    CemuCPUModeMultiCoreInterpreter = 2,
    CemuCPUModeSingleCoreRecompiler = 3,
    CemuCPUModeTwoCoreRecompiler = 4,
    CemuCPUModeMultiCoreRecompiler = 5,
};

typedef NS_ENUM(NSInteger, CemuState) {
    CemuStateStopped = 0,
    CemuStateStarting,
    CemuStateRunning,
    CemuStatePaused,
    CemuStateStopping,
};

/// CAMetalLayer-backed view the core renders the TV or GamePad image into.
/// Size changes are forwarded to the core automatically. A view attached as the GamePad
/// also forwards its touches to the GamePad touch screen unless `touchInputEnabled` is NO.
CEMU_EXPORT
@interface CemuMetalView : UIView
@property (nonatomic, readonly) CAMetalLayer *metalLayer;
/// Drawable size relative to the screen's native scale, 0.25 to 1. Defaults to 1.
@property (nonatomic) CGFloat renderScale;
/// Only used when the view is the GamePad. Defaults to YES.
@property (nonatomic) BOOL touchInputEnabled;
@end

CEMU_EXPORT
@interface CemuGameInfo : NSObject
/// Application title ID. For an update or DLC entry this is the update or DLC ID.
@property (nonatomic, readonly) uint64_t titleId;
/// ID to pass to `startWithTitleId:error:`; for an update or DLC it is the base game it belongs to.
@property (nonatomic, readonly) uint64_t baseTitleId;
@property (nonatomic, readonly, copy) NSString *name;
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, readonly, getter=isBaseGame) BOOL baseGame;
@property (nonatomic, readonly, getter=isUpdate) BOOL update;
@property (nonatomic, readonly, getter=isDLC) BOOL dlc;
@end

CEMU_EXPORT
@interface CemuMemoryStats : NSObject
/// Device RAM, 0 if unknown.
@property (nonatomic, readonly) uint64_t physicalMemory;
/// Memory the process can still allocate before jetsam (os_proc_available_memory), 0 if unknown.
@property (nonatomic, readonly) uint64_t availableMemory;
/// Headroom when the core computed its budget at setup.
@property (nonatomic, readonly) uint64_t availableAtSetup;
/// GPU buffer cache size used for the next title.
@property (nonatomic, readonly) uint64_t bufferCacheSize;
/// Texture governor state of the running title.
@property (nonatomic, readonly) uint64_t governorBaseline;
@property (nonatomic, readonly) uint64_t lowWatermark;
@property (nonatomic, readonly) uint64_t criticalWatermark;
@property (nonatomic, readonly) uint64_t bytesEvicted;
@property (nonatomic, readonly) uint32_t texturesEvicted;
@property (nonatomic, readonly) uint32_t governorPasses;
@end

CEMU_EXPORT
@interface CemuCore : NSObject

@property (class, nonatomic, readonly) CemuCore *sharedInstance NS_SWIFT_NAME(shared);

// MARK: - Setup (once per process)

/// Root for config.xml, keys.txt, otp.bin, seeprom.bin, mlc01, shader caches and saves.
/// Must be set before `setup`.
@property (nonatomic, copy) NSString *dataDirectory;
/// Read-only data (gameProfiles, resources/sharedFonts). Defaults to CemuResources inside cemu.framework.
@property (nonatomic, copy, null_resettable) NSString *resourcesDirectory;
/// Initializes paths, config, title list, audio and input. Blocks for up to a few seconds; call it off the main
/// thread if possible. Safe to call again; later calls return the result of the first one.
- (BOOL)setupWithError:(NSError **)error;
@property (nonatomic, readonly, getter=isSetUp) BOOL setUp;

/// Optional 4 GiB region (exactly 0x100000000 bytes) to back guest memory, e.g. memory donated by a helper
/// process. Call before the first start. Returns NO if the region is rejected.
- (BOOL)offerGuestMemory:(void *)base size:(uint64_t)size;

// MARK: - Configuration (read when a title starts)

/// Defaults to CemuCPUModeTwoCoreInterpreter.
@property (nonatomic) CemuCPUMode cpuMode;
/// Honor single-core requirements in title profiles when the host selects automatic scheduling.
@property (nonatomic) BOOL useGameProfileCPU;
/// Whether the process may map executable memory (debugger attached, or TXM dual mapping).
/// When NO, recompiler modes fall back to the interpreter with the same thread count.
/// The dual-mapped JIT is auto-detected; the DUAL_MAPPED_JIT environment variable (1/0) overrides it.
@property (nonatomic) BOOL jitAvailable;
/// Compile shaders on worker threads instead of stalling the frame. Defaults to YES.
@property (nonatomic) BOOL asyncShaderCompile;
/// TV audio volume, 0 to 100. Applied immediately when a title is running.
@property (nonatomic) NSInteger tvVolume;
/// GamePad audio volume, 0 to 100. Applied immediately when a title is running.
@property (nonatomic) NSInteger gamePadVolume;
/// Further settings (graphics, audio devices, overlays, online) are exposed by CemuConfigWrapper.

// MARK: - Memory

/// Evicts cold textures when the process nears its memory limit. Defaults to YES.
@property (nonatomic) BOOL memoryGovernorEnabled;
/// GPU buffer cache size in bytes for the next title. 0 = sized from device memory (default).
@property (nonatomic) uint64_t bufferCacheSizeOverride;
/// Asks the texture governor for one eviction pass on the next frame, e.g. on a memory warning.
- (void)requestMemoryTrim;
- (CemuMemoryStats *)memoryStats;

// MARK: - Titles

/// Adds a folder that is scanned for games (WUA, WUD, WUX, extracted folders) and rescans it.
- (void)addGameDirectory:(NSString *)path;
/// Rescans every game directory and the MLC.
- (void)refreshGameList;
/// Waits for the current scan, then lists the known titles.
- (NSArray<CemuGameInfo *> *)gamesIncludingUpdates:(BOOL)includeUpdates dlc:(BOOL)includeDLC;
/// Raw TGA icon data from the title's meta folder, or nil.
- (nullable NSData *)iconTGADataForTitleId:(uint64_t)titleId;
/// Registers `path` and returns its base title ID, or 0 when it is not a title (e.g. a bare RPX/ELF).
- (uint64_t)titleIdForGamePath:(NSString *)path;

// MARK: - State

@property (nonatomic, readonly) CemuState state;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly, getter=isPaused) BOOL paused;
/// Title ID of the running title, 0 when stopped or for a standalone RPX.
@property (nonatomic, readonly) uint64_t runningTitleId;

/// Called on the main queue for errors the core would show as an alert (missing keys, bad dumps, ...).
@property (nonatomic, copy, nullable) void (^errorHandler)(NSString *title, NSString *message);
/// Called on the main queue whenever `state` changes.
@property (nonatomic, copy, nullable) void (^stateHandler)(CemuState state);
/// Called on the main queue when the game starts or stops rumble on a port.
@property (nonatomic, copy, nullable) void (^rumbleHandler)(NSInteger port, BOOL active);

// MARK: - Views

/// TV output. Required before starting a title.
@property (nonatomic, strong, nullable) CemuMetalView *tvView;
/// GamePad output and touch screen. Optional; without it the GamePad image is not rendered.
/// Takes effect at the next start.
@property (nonatomic, strong, nullable) CemuMetalView *gamePadView;
/// Which outputs are currently on screen; hidden outputs skip presentation. Defaults to both.
/// For a single-screen layout show only one of the two views and hide the other output here.
- (void)setVisibleOutputsTV:(BOOL)tv gamePad:(BOOL)gamePad;

// MARK: - Lifecycle

/// Boots a game file or folder (WUA, WUD, WUX, extracted title, RPX, ELF) asynchronously.
- (BOOL)startWithGamePath:(NSString *)path error:(NSError **)error;
/// Boots an installed or scanned title asynchronously.
- (BOOL)startWithTitleId:(uint64_t)titleId error:(NSError **)error;
/// Parks the PPC cores, freezes the guest clock and stops audio. Blocks for up to 2 s.
- (void)pause;
- (void)resume;
/// Ends the title and releases the renderer. Blocks until the emulation threads have exited.
/// Another title can be started afterwards in the same process.
- (void)stop;

// MARK: - Input

/// Plugs an emulated controller into `port` (0 to 7). Ports are ordered by number for the game.
- (void)connectControllerAtPort:(NSInteger)port type:(CemuControllerType)type;
- (void)disconnectControllerAtPort:(NSInteger)port;
- (void)setButton:(CemuButton)button pressed:(BOOL)pressed port:(NSInteger)port;
/// Axis values range from -1 to 1. Positive y is up.
- (void)setLeftStickX:(float)x y:(float)y port:(NSInteger)port;
- (void)setRightStickX:(float)x y:(float)y port:(NSInteger)port;
/// Accelerometer in g and rotation rate in rad/s, device axes as reported by Core Motion.
/// `timestamp` is a monotonic time in seconds (e.g. CMDeviceMotion.timestamp).
- (void)setMotionAccelerationX:(float)ax y:(float)ay z:(float)az
                 rotationRateX:(float)gx y:(float)gy z:(float)gz
                     timestamp:(NSTimeInterval)timestamp
                          port:(NSInteger)port;
/// Manual GamePad touch in points of `gamePadView`, for custom overlays.
- (void)setGamePadTouchPoint:(CGPoint)point pressed:(BOOL)pressed;

@end

NS_ASSUME_NONNULL_END
