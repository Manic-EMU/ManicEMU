#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct ManicWalker ManicWalker;
ManicWalker *MWOpen(const char *path, uint32_t gameCode);
void MWClose(ManicWalker *device);
void MWBind(ManicWalker *device);
bool MWDetachIfIdle(ManicWalker *device);
char *MWStatus(ManicWalker *device);
static const int MWEventStrollRefused = 11;
int MWEvent(ManicWalker *device);
bool MWSteps(ManicWalker *device, uint32_t count, int daysAgo);
bool MWReset(ManicWalker *device);
int MWFrame(ManicWalker *device, uint8_t *pixels);
void MWPress(ManicWalker *device, int button, int y);
bool MWBusy(ManicWalker *device);
int MWExchange(int event, uint8_t *data, int count);
void ManicInstallWalker(int (*exchange)(int, uint8_t*, int));
#ifdef __cplusplus
}
#endif
