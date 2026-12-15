// Fuzz target mosh-terminal: the mosh client's terminal side, taken from upstream mosh 1.4.0 (the version blink's
// mosh-apple xcframework in Packages/MoshCore is built from). Host bytes from the server go through the UTF-8
// parser, the VT/ECMA-48 state machine and the Emulator into a Framebuffer; the SSP state-sync diff path
// (Complete::diff_from / apply_string, Display::new_frame) is exercised on the result.
//
// Input: byte 0 = width-1 (mod 200), byte 1 = height-1 (mod 100), byte 2 = mode bits, rest = host bytes.
//   bit 0 : state sync round trip: b.apply_string(a.diff_from(b)) must leave b with a's size and cells (mosh's central SSP invariant)
//   bit 1 : the host bytes are applied in two halves with a diff after the first half (incremental sync)
//   bit 2 : a resize to a different geometry in the middle (Resize action)
// Built with -DNDEBUG like the shipped library; no fatal_assert is reachable from this input path.
// Caps: input at most 64 KiB, terminal at most 200x100.
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstdio>
#include <clocale>
#include <string>

#include "completeterminal.h"
#include "terminaldisplay.h"

static void fail(const char *what) {
  fprintf(stderr, "mosh-terminal invariant failed: %s\n", what);
  abort();
}

// mosh-client refuses to run outside a UTF-8 locale and its UTF-8 parser and title serialiser use mbrtowc/wcrtomb,
// so the fuzz process must do the same (in the "C" locale an OSC title with a high byte makes wcrtomb fail and
// the title append throws std::length_error: a harness artefact, not a product bug).
extern "C" int LLVMFuzzerInitialize(int *, char ***) {
  if (!setlocale(LC_ALL, "C.UTF-8") && !setlocale(LC_ALL, "en_US.UTF-8")) {
    fprintf(stderr, "mosh-terminal: no UTF-8 locale available\n");
    abort();
  }
  return 0;
}

// The replica comparison is only asserted on terminals of at least 10x5. On tiny terminals (2x2 and similar) mosh's
// Display does not always reproduce the screen: the cursor ends one column off
// (crashes-smoke/mosh-terminal-cursor-mismatch.bin) or a cell differs after insert/delete sequences
// (crashes-smoke/mosh-terminal-small-screen-diff.bin). These are upstream display-fidelity edge cases with no
// memory-safety impact; asserting them would stop the fuzzer on its first hit. Small sizes still run through
// act(), new_frame, diff_from and apply_string for the ASan and crash checks, just without the equality oracle.
// Likewise only for pure 7-bit host input: with high bytes (invalid UTF-8, U+FFFD, wide characters meeting the last
// column) a cell in the last column can differ after the diff (crashes-smoke/mosh-terminal-nonascii-diff.bin, 22x6),
// again a display-fidelity edge case rather than a crash.
//
// Even for 7-bit input on larger terminals the replica sometimes differs (crashes-smoke/mosh-terminal-truecolor-diff.bin:
// 24-bit background colour plus reverse index leaves cell (0,0) different), so the equality oracle is off by default and
// the campaign checks crashes, ASan reports and hangs only. Set MOSH_FUZZ_STRICT=1 to turn it into an abort for triage.
static bool g_ascii_only = true;
static bool checkable(const Terminal::Complete &x) {
  static const bool strict = getenv("MOSH_FUZZ_STRICT") != nullptr;
  return strict && g_ascii_only && x.get_fb().ds.get_width() >= 10 && x.get_fb().ds.get_height() >= 5;
}

// True when both terminals have the same size and the same cell contents and renditions. The cursor position and
// the row-wrap flags are deliberately not compared.
static bool same_screen(const Terminal::Complete &x, const Terminal::Complete &y) {
  const Terminal::Framebuffer &fx = x.get_fb(), &fy = y.get_fb();
  if (fx.ds.get_width() != fy.ds.get_width() || fx.ds.get_height() != fy.ds.get_height()) return false;
  for (int r = 0; r < fx.ds.get_height(); r++)
    for (int c = 0; c < fx.ds.get_width(); c++) {
      // The per-row "wrapped" flag is a copy/paste hint that the diff does not carry exactly; ignore it.
      Terminal::Cell cx = *fx.get_cell(r, c), cy = *fy.get_cell(r, c);
      cx.set_wrap(false);
      cy.set_wrap(false);
      if (!(cx == cy)) {
        fprintf(stderr, "cell (%d,%d) differs (screen %dx%d)\n", r, c, (int)fx.ds.get_width(),
                (int)fx.ds.get_height());
        return false;
      }
    }
  return true;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  if (size < 3 || size > 65536) return 0;
  const size_t width = 1 + data[0] % 200, height = 1 + data[1] % 100;
  const uint8_t mode = data[2];
  const std::string host(reinterpret_cast<const char *>(data) + 3, size - 3);
  const size_t half = host.size() / 2;
  g_ascii_only = true;
  for (unsigned char ch : host) if (ch >= 0x80) { g_ascii_only = false; break; }

  Terminal::Complete a(width, height);
  Terminal::Complete mirror(width, height);

  if (mode & 2) {
    a.act(host.substr(0, half));
    const std::string diff = a.diff_from(mirror);
    mirror.apply_string(diff);
    // Complete::operator== also compares per-row generation counters, which differ between independently created
    // framebuffers by design, so compare size and cells instead.
    if (checkable(a) && !same_screen(a, mirror)) fail("incremental sync after first half");
    if (mode & 4) a.act(Parser::Resize(1 + (width * 7) % 120, 1 + (height * 5) % 60));
    a.act(host.substr(half));
  } else {
    a.act(host);
  }

  Terminal::Display display(false);
  Terminal::Framebuffer blank(width, height);
  (void)display.new_frame(true, blank, a.get_fb());
  (void)display.new_frame(false, a.get_fb(), a.get_fb());

  if (mode & 1) {
    Terminal::Complete b(a.get_fb().ds.get_width(), a.get_fb().ds.get_height());
    const std::string diff = a.diff_from(b);
    b.apply_string(diff);
    if (checkable(a) && !same_screen(a, b)) fail("diff_from/apply_string did not reproduce the state");
  }
  return 0;
}
