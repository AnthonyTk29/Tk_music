#ifndef RUNNER_FLOATING_BUBBLE_H_
#define RUNNER_FLOATING_BUBBLE_H_

#include <functional>
#include <string>
#include <vector>

// Burbuja siempre encima. No depende de Flutter: el plugin traduce el
// mapa del canal a BubbleSnapshot. Así el mismo dibujo se puede compilar
// y mirar fuera de la app.
struct BubbleDevice {
  std::string id;
  std::string name;
  bool enabled = true;
  int volume = 80;
  bool supports_live = true;
  bool switch_enabled = true;
  std::string receive_label;
  int delay_ms = 0;
  std::string sync_label;
  std::string channels;
  bool show_channels = false;
};

struct BubbleSnapshot {
  bool transmitting = false;
  bool panel_open = false;
  int receiving_count = 0;
  std::string source_label = "Sonido de la PC";
  std::string status;
  bool can_transmit = false;
  bool show_connect = false;
  std::string transport_label;
  std::string receiving_from;
  int receive_level = 0;
  bool listening = false;
  bool show_sync = false;
  bool auto_sync = true;
  std::vector<BubbleDevice> devices;
};

class FloatingBubble {
 public:
  using ActionFn = std::function<void(const std::string& type,
                                      const std::string& id,
                                      bool enabled,
                                      int volume)>;

  void SetActionHandler(ActionFn handler);
  void Show(const BubbleSnapshot& snapshot);
  void Hide();

 private:
  ActionFn action_;
};

#endif  // RUNNER_FLOATING_BUBBLE_H_
