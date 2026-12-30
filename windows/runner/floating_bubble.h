#ifndef RUNNER_FLOATING_BUBBLE_H_
#define RUNNER_FLOATING_BUBBLE_H_

#include <flutter/encodable_value.h>

#include <functional>
#include <string>

// Burbuja siempre encima de las demás ventanas. Flutter 3.32 no tiene
// multi-ventana estable, así que la ventana es Win32 y el estado lo manda
// Dart por el canal tk_music/floating_live.
class FloatingBubble {
 public:
  using ActionFn = std::function<void(const std::string& type,
                                      const flutter::EncodableMap& payload)>;

  void SetActionHandler(ActionFn handler);
  void Show(const flutter::EncodableMap& snapshot);
  void Hide();

 private:
  ActionFn action_;
};

#endif  // RUNNER_FLOATING_BUBBLE_H_
