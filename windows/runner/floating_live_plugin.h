#ifndef RUNNER_FLOATING_LIVE_PLUGIN_H_
#define RUNNER_FLOATING_LIVE_PLUGIN_H_

#include <flutter/plugin_registrar_windows.h>

// Canal tk_music/floating_live (+ /events): captura en vivo, reproducción
// del vivo y la burbuja siempre encima.
void RegisterFloatingLivePlugin(flutter::PluginRegistrarWindows* registrar);

#endif  // RUNNER_FLOATING_LIVE_PLUGIN_H_
