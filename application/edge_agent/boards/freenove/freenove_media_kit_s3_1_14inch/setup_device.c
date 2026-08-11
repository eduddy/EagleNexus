/*
 * SPDX-FileCopyrightText: 2026 Espressif Systems (Shanghai) CO LTD
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Freenove Media Kit for ESP32-S3 (FNK0102A, 1.14") - board-specific device
 * factories. Provides the ST7789 panel factory that dev_display_lcd's SPI
 * sub-driver calls back into.
 */
#include <string.h>
#include "esp_log.h"
#include "esp_lcd_panel_vendor.h"
#include "esp_lcd_panel_ops.h"

static const char *TAG = "FNK0102A_SETUP";

/* The visible 135x240 area of the panel starts at (52, 40) inside the ST7789's
 * 240x320 GRAM. Swap these two values if board_devices.yaml sets swap_xy. */
#define FNK0102A_LCD_OFFSET_X  52
#define FNK0102A_LCD_OFFSET_Y  40

esp_err_t lcd_panel_factory_entry_t(esp_lcd_panel_io_handle_t io,
                                    const esp_lcd_panel_dev_config_t *panel_dev_config,
                                    esp_lcd_panel_handle_t *ret_panel)
{
    esp_lcd_panel_dev_config_t panel_dev_cfg = {0};
    memcpy(&panel_dev_cfg, panel_dev_config, sizeof(esp_lcd_panel_dev_config_t));

    esp_err_t ret = esp_lcd_new_panel_st7789(io, &panel_dev_cfg, ret_panel);
    if (ret != ESP_OK) {
        ESP_LOGE(TAG, "esp_lcd_new_panel_st7789 failed: %s", esp_err_to_name(ret));
        return ret;
    }

    ret = esp_lcd_panel_set_gap(*ret_panel, FNK0102A_LCD_OFFSET_X, FNK0102A_LCD_OFFSET_Y);
    if (ret != ESP_OK) {
        ESP_LOGW(TAG, "esp_lcd_panel_set_gap failed: %s", esp_err_to_name(ret));
    }
    return ESP_OK;
}
