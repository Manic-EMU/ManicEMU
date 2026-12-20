#ifndef MANIC_VMU_H
#define MANIC_VMU_H
#include <stdint.h>
#include "../../Pokewalker/ManicWalker.h"
#include <stdbool.h>
#include <stddef.h>

typedef struct ManicVMU ManicVMU;
ManicVMU *ManicVMUOpen(const char *bios, const uint8_t *flash, size_t size);
void ManicVMUClose(ManicVMU *vm);
int ManicVMUStep(ManicVMU *vm, uint64_t ns, uint8_t buttons, uint8_t *pixels);
bool ManicVMUCopyFlash(ManicVMU *vm, uint8_t *bytes, size_t size);
size_t ManicVMUTone(ManicVMU *vm, uint8_t *samples, size_t capacity, uint32_t *rate);
#endif
