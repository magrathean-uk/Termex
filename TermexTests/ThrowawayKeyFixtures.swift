// Throwaway OpenSSH test keys made with ssh-keygen for tests only. Never used anywhere else.
// This file is allowlisted in .gitleaks.toml; keep real or reused keys out of it.

enum ThrowawayKeyFixtures {
    /// Throwaway key encrypted with the passphrase "fixture-pass" (bcrypt, one round).
    static let encryptedEd25519FixturePass = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABDq1T5sf2
    uCsBpFxd+0SoNyAAAAAQAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIIHyCG0Oj7BybrVH
    aj9pS264Zmtm48yo4Nf4b+hvt6z1AAAAkGUxCcK/QSFrYNRFg91zkHsn24xZ4sJqAtKYBF
    gjL9LsI6eP+hr5gyxkf/34gEXE7+HxOhFzP1amVaNv7BwQmntdpTD8qWZOWYsZZ4QQVm5/
    a6/6PqdLGjKQNM+mL6S3BqM1q5lBlfZq3zdJ3r2Knpk2NgVV+DJNlM1/LglqIhESWJw5/w
    gOZq1vQ8A6ZmwaIQ==
    -----END OPENSSH PRIVATE KEY-----

    """
}
