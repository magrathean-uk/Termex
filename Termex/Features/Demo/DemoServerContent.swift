import Foundation

/// Sample files for the demo server sandbox. Paths are relative to the
/// sandbox root, which the demo shell and SFTP browser present as `/`.
enum DemoServerContent {
    static var banner: String {
        let lastLogin = Date().addingTimeInterval(-3 * 3_600).formatted(date: .abbreviated, time: .shortened)
        return [
            "\u{1B}[1;36mTermex Demo Server\u{1B}[0m",
            "Simulated on this device. No network.",
            "",
            "  Load 0.08 · Disk 42% · Memory 31%",
            "",
            "  Try \u{1B}[1mls -la\u{1B}[0m, \u{1B}[1mcat README.md\u{1B}[0m or \u{1B}[1mhelp\u{1B}[0m",
            "  Toolbar: Files, Forwards, Snippets",
            "",
            "Last login: \(lastLogin) from 10.0.0.2",
            "",
        ].joined(separator: "\r\n")
    }

    static let executables: [(String, Int)] = [
        ("home/demo/scripts/deploy.sh", 0o755),
        ("home/demo/scripts/backup.sh", 0o755),
    ]

    static let emptyFolders = [
        "home/demo/uploads",
        "tmp",
    ]

    static var files: [(String, Data)] {
        [
            ("etc/hostname", text("\(DemoServer.machineName)\n")),
            ("etc/os-release", text("""
            PRETTY_NAME="Ubuntu 24.04 LTS (Termex demo)"
            NAME="Ubuntu"
            VERSION_ID="24.04"
            ID=ubuntu

            """)),
            ("etc/nginx/sites-enabled/website.conf", text("""
            server {
                listen 80;
                server_name demo.termex.app;
                root /home/demo/projects/website;

                location /api/ {
                    proxy_pass http://127.0.0.1:3000/;
                }
            }

            """)),
            ("var/log/syslog", text(syslog)),
            ("home/demo/.bashrc", text("""
            # ~/.bashrc
            export EDITOR=nano
            alias ll='ls -l'
            alias la='ls -la'

            """)),
            ("home/demo/README.md", text("""
            # Welcome to the Termex demo server

            Everything here is simulated on your device. Nothing connects to the
            internet, and you can change anything without breaking it.

            ## Things to try

            - Terminal: `ls -la`, `cat notes/todo.md`, `tail -n 5 logs/app.log`,
              `grep error logs/app.log`, `./scripts/deploy.sh staging`, `help`.
            - Write a file: `echo hello > hello.txt`, then open Files.
            - Files (SFTP): browse folders, open and edit `notes/todo.md`, rename,
              change permissions, create folders, delete files.
            - Transfers: download `backups/site-backup-2026-09-30.tar.gz`, or
              upload a photo or file into `uploads/`.
            - Forwards: start the 8080 -> localhost:3000 forward and open the
              web preview.
            - Snippets: run a saved command with one tap.

            """)),
            ("home/demo/notes/todo.md", text("""
            # Server to-do

            - [x] Renew TLS certificate
            - [x] Rotate deploy key
            - [ ] Move nightly backup to 02:00
            - [ ] Upgrade Python to 3.13
            - [ ] Add uptime check for /api/health

            """)),
            ("home/demo/projects/website/index.html", webPage),
            ("home/demo/projects/website/styles.css", text("""
            :root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }
            body { margin: 0; padding: 32px; }
            h1 { font-size: 28px; }
            .ok { color: #1a9d55; }

            """)),
            ("home/demo/projects/api/server.py", text("""
            from http.server import BaseHTTPRequestHandler, HTTPServer
            import json


            class Handler(BaseHTTPRequestHandler):
                def do_GET(self):
                    body = json.dumps({"status": "ok", "service": "demo-api"}).encode()
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.end_headers()
                    self.wfile.write(body)


            if __name__ == "__main__":
                HTTPServer(("127.0.0.1", 3000), Handler).serve_forever()

            """)),
            ("home/demo/projects/api/requirements.txt", text("gunicorn==23.0.0\nrequests==2.32.3\n")),
            ("home/demo/projects/api/config.yaml", text("""
            port: 3000
            log_level: info
            database:
              host: 127.0.0.1
              name: demo

            """)),
            ("home/demo/scripts/deploy.sh", text("""
            #!/usr/bin/env bash
            # Usage: ./scripts/deploy.sh [staging|production]
            set -euo pipefail
            TARGET="${1:-staging}"
            echo "Deploying website to $TARGET"
            rsync -az projects/website/ "deploy@$TARGET:/srv/www/"
            ssh "deploy@$TARGET" sudo systemctl reload nginx

            """)),
            ("home/demo/scripts/backup.sh", text("""
            #!/usr/bin/env bash
            set -euo pipefail
            STAMP=$(date +%F)
            tar -czf "backups/site-backup-$STAMP.tar.gz" projects/website

            """)),
            ("home/demo/logs/app.log", text(appLog)),
            ("home/demo/logs/nginx-access.log", text(accessLog)),
            ("home/demo/backups/site-backup-2026-09-30.tar.gz", archive(seed: 3, size: 2 * 1024 * 1024)),
        ]
    }

    static var webPage: Data {
        text("""
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>Demo API</title>
          <style>
            :root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }
            body { margin: 0; padding: 32px 24px; line-height: 1.5; }
            .ok { color: #1a9d55; font-weight: 600; }
            code { background: rgba(127,127,127,.15); padding: 2px 6px; border-radius: 6px; }
          </style>
        </head>
        <body>
          <h1>Demo API</h1>
          <p class="ok">● Service is running</p>
          <p>This page is served through the Termex port forward
          <code>127.0.0.1:8080 → localhost:3000</code> on the demo server.</p>
          <p>In demo mode the forward is simulated on this device.</p>
        </body>
        </html>

        """)
    }

    /// Deterministic filler so downloads show real progress.
    static func archive(seed: UInt64, size: Int) -> Data {
        var state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        var bytes = [UInt8](repeating: 0, count: size)
        for index in bytes.indices {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[index] = UInt8(truncatingIfNeeded: state >> 33)
        }
        bytes[0] = 0x1F
        if size > 1 { bytes[1] = 0x8B }
        return Data(bytes)
    }

    private static func text(_ string: String) -> Data {
        Data(string.utf8)
    }

    private static var appLog: String {
        let base = Date().addingTimeInterval(-6 * 3_600)
        let formatter = ISO8601DateFormatter()
        let messages = [
            "INFO  request GET /api/health 200 3ms",
            "INFO  request GET /api/items 200 18ms",
            "INFO  cache hit ratio 0.94",
            "WARN  slow query items.list 412ms",
            "INFO  request POST /api/items 201 27ms",
            "ERROR upstream timeout calling payments (retrying)",
            "INFO  retry succeeded payments 1 attempt",
            "INFO  request GET /api/items/42 200 9ms",
        ]
        return (0..<120).map { index in
            "\(formatter.string(from: base.addingTimeInterval(Double(index) * 180))) \(messages[index % messages.count])"
        }.joined(separator: "\n") + "\n"
    }

    private static var accessLog: String {
        let paths = ["/", "/styles.css", "/api/health", "/api/items", "/favicon.ico", "/api/items/42"]
        let statuses = [200, 200, 200, 200, 404, 200]
        return (0..<200).map { index in
            let slot = index % paths.count
            return "10.0.0.\(2 + index % 7) - - [01/Oct/2026:0\(index % 10):\(String(format: "%02d", index % 60)):11 +0000] \"GET \(paths[slot]) HTTP/1.1\" \(statuses[slot]) \(512 + index * 3) \"-\" \"Mozilla/5.0\""
        }.joined(separator: "\n") + "\n"
    }

    private static var syslog: String {
        """
        Oct  1 06:00:01 demo-server CRON[1021]: (demo) CMD (/home/demo/scripts/backup.sh)
        Oct  1 06:00:03 demo-server systemd[1]: Started nginx.service.
        Oct  1 06:12:44 demo-server sshd[1180]: Accepted publickey for demo from 10.0.0.2 port 52144 ssh2

        """
    }
}
