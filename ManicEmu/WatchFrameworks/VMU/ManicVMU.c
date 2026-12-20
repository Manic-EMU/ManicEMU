#include "ManicVMU.h"
#include <evmu/hw/evmu_device.h>
#include <evmu/hw/evmu_rom.h>
#include <evmu/hw/evmu_flash.h>
#include <evmu/hw/evmu_gamepad.h>
#include <evmu/hw/evmu_lcd.h>
#include <evmu/hw/evmu_buzzer.h>
#include <evmu/types/evmu_ibehavior.h>
#include <string.h>

static bool succeeded(GBL_RESULT result) { return GBL_RESULT_SUCCESS(result); }

ManicVMU *ManicVMUOpen(const char *bios, const uint8_t *flash, size_t size) {
    if (!flash || size != EVMU_FLASH_SIZE) return NULL;
    EvmuDevice *device = EvmuDevice_create();
    if (!device) return NULL;
    // A null path leaves libevmu in its built-in software BIOS mode, starting at flash bank 0.
    if (bios) {
        EvmuRom_loadBios(device->pRom, bios);
        EVMU_BIOS_TYPE type = EvmuRom_biosType(device->pRom);
        if (type != EVMU_BIOS_TYPE_AMERICAN_IMAGE_V1_05 && type != EVMU_BIOS_TYPE_JAPANESE_IMAGE_V1_04)
            goto failed;
        EvmuRom_skipBiosSetup(device->pRom, GBL_TRUE);
    }
    if (!succeeded(EvmuFlash_writeBytes(device->pFlash, 0, flash, &size)) || size != EVMU_FLASH_SIZE)
        goto failed;
    if (!succeeded(EvmuIBehavior_reset(EVMU_IBEHAVIOR(device)))) goto failed;
    return (ManicVMU *)device;
failed:
    EvmuDevice_unref(device);
    return NULL;
}

void ManicVMUClose(ManicVMU *vm) {
    if (vm) EvmuDevice_unref((EvmuDevice *)vm);
}

int ManicVMUStep(ManicVMU *vm, uint64_t ns, uint8_t buttons, uint8_t *pixels) {
    EvmuDevice *device = (EvmuDevice *)vm;
    EvmuGamepad *pad = device->pGamepad;
    pad->up = !!(buttons & 1);
    pad->down = !!(buttons & 2);
    pad->left = !!(buttons & 4);
    pad->right = !!(buttons & 8);
    pad->a = !!(buttons & 16);
    pad->b = !!(buttons & 32);
    pad->mode = !!(buttons & 64);
    pad->sleep = !!(buttons & 128);
    if (!succeeded(EvmuIBehavior_update(EVMU_IBEHAVIOR(device), ns))) return -1;
    // HLE reset and sleep handlers return to PC zero in ROM, where there is no code to run.
    if (EvmuRom_biosType(device->pRom) == EVMU_BIOS_TYPE_EMULATED && EvmuRom_biosActive(device->pRom))
        return -2;
    EvmuLcd *lcd = device->pLcd;
    memset(pixels, 0, 192);
    if (!EvmuLcd_screenEnabled(lcd)) return 0;
    for (unsigned y = 0; y < 32; y++)
        for (unsigned x = 0; x < 48; x++)
            if (EvmuLcd_pixel(lcd, x, y)) pixels[y * 6 + x / 8] |= 1 << (x % 8);
    return EvmuLcd_icons(lcd);
}

bool ManicVMUCopyFlash(ManicVMU *vm, uint8_t *bytes, size_t size) {
    EvmuDevice *device = (EvmuDevice *)vm;
    return size == EVMU_FLASH_SIZE && succeeded(EvmuFlash_readBytes(device->pFlash, 0, bytes, &size))
        && size == EVMU_FLASH_SIZE;
}

size_t ManicVMUTone(ManicVMU *vm, uint8_t *samples, size_t capacity, uint32_t *rate) {
    EvmuBuzzer *buzzer = ((EvmuDevice *)vm)->pBuzzer;
    if (!EvmuBuzzer_isActive(buzzer)) return 0;
    size_t length = EvmuBuzzer_pcmSamples(buzzer);
    if (!length || length > capacity) return 0;
    *rate = EvmuBuzzer_pcmFrequency(buzzer);
    memcpy(samples, EvmuBuzzer_pcmBuffer(buzzer), length);
    return length;
}
