#ifndef MGBA_FRAMEWORK_H
#define MGBA_FRAMEWORK_H

// These match the watchOS static library. ENABLE_DIRECTORIES changes the layout
// of struct mCore; defining it here keeps Swift on the same layout.
#ifndef ENABLE_VFS
#define ENABLE_VFS
#endif
#ifndef ENABLE_DIRECTORIES
#define ENABLE_DIRECTORIES
#endif
#ifndef ENABLE_VFS_FD
#define ENABLE_VFS_FD
#endif

#include "mgba/core/core.h"
#include "mgba/core/interface.h"
#include "mgba/core/log.h"
#include "mgba/gba/core.h"
#include "mgba/gba/interface.h"
#include "mgba-util/audio-buffer.h"
#include "mgba-util/vfs.h"

// Thin wrappers so Swift never copies struct mCore to change a field, and never
// has to call the function pointers named init and deinit.

static void MGBADiscardLog(struct mLogger *logger, int category, enum mLogLevel level, const char *format, va_list args) {
	(void)logger;
	(void)category;
	(void)level;
	(void)format;
	(void)args;
}

static struct mLogger MGBADiscardLogger = {
	.log = MGBADiscardLog,
};

static inline struct mCore *MGBACoreCreate(void) {
	mLogSetDefaultLogger(&MGBADiscardLogger);
	struct mCore *core = GBACoreCreate();
	if (!core) {
		return 0;
	}
	if (!core->init(core)) {
		free(core);
		return 0;
	}
	mCoreInitConfig(core, 0);
	return core;
}

static inline void MGBACoreClose(struct mCore *core) {
	if (!core) {
		return;
	}
	mCoreConfigDeinit(&core->config);
	core->deinit(core);
}

// 0x100 is GBA_AUDIO_VOLUME_MAX. skipBios matches ares Fast Boot: the logo is
// skipped and the loaded BIOS still serves SWI calls.
static inline void MGBACorePrepare(struct mCore *core, mColor *pixels, size_t stride, bool muted) {
	core->setVideoBuffer(core, pixels, stride);
	core->opts.useBios = true;
	core->opts.skipBios = true;
	core->opts.frameskip = 0;
	core->opts.volume = 0x100;
	core->opts.mute = muted;
	core->loadConfig(core, &core->config);
}

// Leave this false when no BIOS was loaded so reset does not search the config directory.
static inline void MGBACoreSetUseBIOS(struct mCore *core, bool use) {
	core->opts.useBios = use;
}

static inline void MGBACoreSetMuted(struct mCore *core, bool muted) {
	core->opts.mute = muted;
	core->opts.volume = 0x100;
	core->loadConfig(core, &core->config);
}

static inline struct VFile *MGBAOpenRead(const char *path) {
	return VFileOpen(path, O_RDONLY);
}

// Creates the file when it is missing and leaves an existing battery file intact.
static inline struct VFile *MGBAOpenSave(const char *path) {
	return VFileOpen(path, O_RDWR | O_CREAT);
}

static inline bool MGBACoreLoadROM(struct mCore *core, struct VFile *vf) {
	if (!vf) {
		return false;
	}
	if (core->loadROM(core, vf)) {
		return true;
	}
	vf->close(vf);
	return false;
}

static inline bool MGBACoreLoadBIOS(struct mCore *core, struct VFile *vf) {
	if (!vf) {
		return false;
	}
	if (core->loadBIOS(core, vf, 0)) {
		return true;
	}
	vf->close(vf);
	return false;
}

static inline bool MGBACoreLoadSave(struct mCore *core, struct VFile *vf) {
	if (!vf) {
		return false;
	}
	if (core->loadSave(core, vf)) {
		return true;
	}
	vf->close(vf);
	return false;
}

static inline void MGBACoreReset(struct mCore *core) {
	core->reset(core);
	struct mAudioBuffer *audio = core->getAudioBuffer(core);
	if (audio) {
		mAudioBufferClear(audio);
	}
}

static inline void MGBACoreRunFrame(struct mCore *core) {
	core->runFrame(core);
}

static inline void MGBACoreSetKeys(struct mCore *core, uint32_t keys) {
	core->setKeys(core, keys);
}

static inline unsigned MGBACoreSampleRate(struct mCore *core) {
	return core->audioSampleRate(core);
}

static inline struct mAudioBuffer *MGBACoreAudio(struct mCore *core) {
	return core->getAudioBuffer(core);
}

static inline size_t MGBACoreStateSize(struct mCore *core) {
	return core->stateSize(core);
}

static inline bool MGBACoreSaveState(struct mCore *core, void *state) {
	return core->saveState(core, state);
}

static inline bool MGBACoreLoadState(struct mCore *core, const void *state) {
	if (!core->loadState(core, state)) {
		return false;
	}
	struct mAudioBuffer *audio = core->getAudioBuffer(core);
	if (audio) {
		mAudioBufferClear(audio);
	}
	return true;
}

#endif
