import Foundation

/// Commands used on Debian hosts for monitoring.
enum SSHCommand {
    case fastPoll          // core metrics every poll
    case slowPoll          // processes, services, public IP
    case services          // standalone services refresh
    case recentJournal(minutesBack: Int)  // recent log events
    case capabilities      // one-time capability detection
    case temperature       // temperature readings from lm-sensors
    case smartHealth       // SMART disk health data
    case detectDistro      // Detect OS distribution
    case keepAlive

    var raw: String {
        switch self {
        case .detectDistro:
            return "cat /etc/os-release"
        case .fastPoll:
            return """
            printf '[UPTIME]\\n';        cat /proc/uptime;
            printf '\\n[LOAD]\\n';        cat /proc/loadavg;
            printf '\\n[MEMINFO]\\n';     cat /proc/meminfo;
            printf '\\n[CPU_STAT]\\n';    cat /proc/stat;
            printf '\\n[NET_DEV]\\n';     cat /proc/net/dev;
            printf '\\n[DISKSTATS]\\n';   cat /proc/diskstats;
            printf '\\n[DF]\\n';          df -B1 -PT 2>/dev/null;
            printf '\\n[THERMAL]\\n';     cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null || true;
            """
        case .slowPoll:
            return """
            printf '\\n[PUBLIC_IP]\\n';
            if command -v curl >/dev/null 2>&1; then
              curl -4 -m 3 -s https://ifconfig.me || echo '';
            elif command -v wget >/dev/null 2>&1; then
              wget -4 -qO- --timeout=3 https://ifconfig.me || echo '';
            else
              echo '';
            fi
            """
        case .services:
            return """
            printf '[SERVICES]\\n';
            systemctl list-units --type=service --all --no-legend --no-pager || true;

            printf '\\n[SERVICES_FAILED]\\n';
            systemctl --failed --type=service --no-legend --no-pager || true;
            """
        case .recentJournal(let minutesBack):
            return """
            journalctl --since='-\(minutesBack) minutes' --output=json --no-pager --lines=400
            """
        case .capabilities:
            return """
            set +e
            uname -r || true
            command -v lsblk >/dev/null 2>&1 && echo HAS_LSBLK || true
            lsblk -J >/dev/null 2>&1 && echo HAS_LSBLK_JSON || true
            ip -j addr >/dev/null 2>&1 && echo HAS_IP_JSON || true
            command -v iostat >/dev/null 2>&1 && echo HAS_SYSSTAT || true
            command -v sensors >/dev/null 2>&1 && echo HAS_SENSORS || true
            command -v smartctl >/dev/null 2>&1 && echo HAS_SMART || true
            command -v nvme >/dev/null 2>&1 && echo HAS_NVME || true
            command -v ethtool >/dev/null 2>&1 && echo HAS_ETHTOOL || true
            command -v docker >/dev/null 2>&1 && echo HAS_DOCKER || true
            exit 0
            """
        case .temperature:
            return """
            printf '[SENSORS]\\n';
            if command -v sensors >/dev/null 2>&1; then
              sensors -j 2>/dev/null || sensors 2>/dev/null || true;
            else
              echo 'NO_SENSORS';
            fi
            printf '\\n[THERMAL_ZONES]\\n';
            for zone in /sys/class/thermal/thermal_zone*; do
              if [ -d "$zone" ]; then
                name=$(cat "$zone/type" 2>/dev/null || echo "unknown");
                temp=$(cat "$zone/temp" 2>/dev/null || echo "0");
                echo "$name:$temp";
              fi
            done
            printf '\\n[CPU_TEMP]\\n';
            cat /sys/class/hwmon/hwmon*/temp*_input 2>/dev/null | head -1 || true;
            """
        case .smartHealth:
            return """
            printf '[SMART_DEVICES]\\n';
            if command -v smartctl >/dev/null 2>&1; then
              for dev in /dev/sd[a-z] /dev/nvme[0-9]n[0-9]; do
                if [ -b "$dev" ]; then
                  printf '\\n[SMART_%s]\\n' "$(basename $dev)";
                  sudo smartctl -a "$dev" 2>/dev/null || echo "ACCESS_DENIED";
                fi
              done
            else
              echo 'NO_SMARTCTL';
            fi
            """
        case .keepAlive:
            return "echo ok"
        }
    }
}
