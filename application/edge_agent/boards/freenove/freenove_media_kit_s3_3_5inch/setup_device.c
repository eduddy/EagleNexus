/*
 * SPDX-FileCopyrightText: 2026 Espressif Systems (Shanghai) CO LTD
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Freenove Media Kit for ESP32-S3 (FNK0102B, 3.5") - board-specific device
 * factories. Provides the ST7796 panel factory that dev_display_lcd's SPI
 * sub-driver calls back into.
 */
#include "esp_lcd_st7796.h"

esp_err_t lcd_panel_factory_entry_t(esp_lcd_panel_io_handle_t io,
                                    const esp_lcd_panel_dev_config_t *panel_dev_config,
                                    esp_lcd_panel_handle_t *ret_panel)
{
    return esp_lcd_new_panel_st7796(io, panel_dev_config, ret_panel);
}
