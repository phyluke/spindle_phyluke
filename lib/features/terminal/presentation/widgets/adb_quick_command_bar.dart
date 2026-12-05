import 'dart:async';

import 'package:flutter/material.dart';
import 'package:spindle/features/terminal/presentation/terminal_session_controller.dart';
import 'package:spindle_vt/spindle_vt.dart';

class AdbQuickCommandBar extends StatelessWidget {
  const AdbQuickCommandBar({required this.session, super.key});

  final TerminalSessionController session;

  static const _ipWifiCommand =
      "wifiInfo=\$(dumpsys wifi 2>/dev/null | grep -m 1 'mWifiInfo'); "
      "supplicant=\$(printf '%s\\n' \"\$wifiInfo\" | sed -n 's/.*Supplicant state: \\([^,]*\\).*/\\1/p'); "
      'linkInfo=\$(ip -o link show dev wlan0 2>/dev/null); '
      'linkState=\$(cat /sys/class/net/wlan0/operstate 2>/dev/null); '
      "if [ \"\$supplicant\" = COMPLETED ]; then printf 'Wi-Fi status: Connected\\n'; "
      "elif [ -n \"\$supplicant\" ]; then printf 'Wi-Fi status: %s\\n' \"\$supplicant\"; "
      "else printf 'Wi-Fi status: %s\\n' \"\${linkState:-Unknown}\"; fi; "
      "printf 'Interface: wlan0\\n'; printf '%s\\n' \"\$linkInfo\" | "
      "awk '{for (i=1;i<=NF;i++) {if (\$i==\"mtu\") mtu=\$(i+1); if (\$i==\"link/ether\") mac=\$(i+1)}} "
      "END {if (mac) print \"MAC address: \" mac; if (mtu) print \"MTU: \" mtu}'; "
      "ip -4 -o addr show dev wlan0 2>/dev/null | awk '{print \"IPv4 address: \" \$4; if (\$5 == \"brd\") print \"Broadcast: \" \$6}'; "
      "ip -6 -o addr show dev wlan0 scope global 2>/dev/null | awk '{print \"IPv6 address: \" \$4}'; "
      "ip -4 route show table all 2>/dev/null | awk '/^default/ && /dev wlan0/ "
      "{for (i=1;i<=NF;i++) if (\$i==\"via\") {print \"Gateway: \" \$(i+1); exit}}'; "
      "dnsLine=\$(dumpsys connectivity 2>/dev/null | grep -m 1 -o 'DnsAddresses: \\[[^]]*\\]'); "
      "if [ -n \"\$dnsLine\" ]; then printf '%s\\n' \"\$dnsLine\" | "
      "sed 's/DnsAddresses: //; s/\\///g' | awk '{print \"DNS servers: \" \$0}'; fi; "
      'for dnsProp in net.dns1 net.dns2 net.dns3 net.dns4; do '
      'dnsValue=\$(getprop "\$dnsProp" 2>/dev/null); '
      'if [ -n "\$dnsValue" ] && [ "\$dnsValue" != 0.0.0.0 ]; '
      "then printf 'DNS server: %s\\n' \"\$dnsValue\"; fi; done; "
      "ip -4 -o addr show scope global 2>/dev/null | awk '\$2 != \"wlan0\" {print \"Other interface: \" \$2 \" \" \$4}'; "
      'proxy=\$(settings get global http_proxy 2>/dev/null); '
      'if [ -z "\$proxy" ] || [ "\$proxy" = null ] || [ "\$proxy" = :0 ]; '
      "then printf 'Proxy: None\\n'; else printf 'Proxy: %s\\n' \"\$proxy\"; fi; "
      "wifiDetails=\$(printf '%s\\n' \"\$wifiInfo\" | "
      "awk -F', ' '{sub(/^.*mWifiInfo /,\"\"); for (i=1;i<=NF;i++) print \"  \" \$i}'); "
      "if [ -n \"\$wifiDetails\" ]; then printf 'Wi-Fi details:\\n%s\\n' \"\$wifiDetails\"; "
      "else printf 'Wi-Fi radio details: Unavailable\\n'; fi";

  static const _commands = <(String, String, IconData)>[
    ('Battery', 'dumpsys battery', Icons.battery_std_rounded),
    (
      'Device info',
      'echo "Model: \$(getprop ro.product.model)"; '
          'echo "Android: \$(getprop ro.build.version.release)"; '
          'echo "Display: \$(wm size) @ \$(wm density)dpi"; '
          'echo "Kernel: \$(uname -r)"',
      Icons.info_outline_rounded,
    ),
    (
      'IP / Wi-Fi',
      _ipWifiCommand,
      Icons.wifi_rounded,
    ),
    ('Processes', 'ps -A | head -n 25', Icons.memory_rounded),
    ('Storage', 'df -h /data /sdcard 2>/dev/null || df -h', Icons.storage_rounded),
  ];

  void _run(String command) {
    session.sendText(command);
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 120), () {
        session.sendKey(TerminalKey.enter);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        itemCount: _commands.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final (label, command, icon) = _commands[index];
          return ActionChip(
            avatar: Icon(icon, size: 15),
            label: Text(label),
            onPressed: session.isConnected ? () => _run(command) : null,
          );
        },
      ),
    );
  }
}
