// Fuzz target mosh-fragment: the mosh datagram payload layers that sit above the AES-OCB packet (upstream
// mosh 1.4.0, same source as blink's mosh-apple): Network::Fragment parsing, FragmentAssembly, Fragmenter,
// zlib decompression, TransportBuffers::Instruction (protobuf) and the host/user message appliers.
// The OCB layer itself is not fuzzed: a forged packet fails authentication, so no input gets past it.
//
// Input: byte 0 = mode, rest = payload.
//   0  Fragment(string)      raw datagram payload (the product aborts with fatal_assert on fewer than 10 bytes,
//                            a by-design check on authenticated data; the harness skips shorter inputs).
//                            Oracle: Fragment(f.tostring()) == f.
//   1  FragmentAssembly      records [u16 length][fragment bytes] (at most 32 records) are added in order; the
//                            harness never calls get_assembly (its decompress/parse failures are fatal_assert
//                            by design); oracle: no trap, add_fragment's own consistency.
//   2  Fragmenter round trip the payload is parsed as an Instruction (skipped if it is not one), fragmented at an
//                            MTU taken from the first two bytes, delivered in a rotated order with one duplicate,
//                            and must reassemble to an identical Instruction.
//   3  hostile compressed    zlib stream -> Instruction -> HostMessage -> Terminal::Complete::apply_string; each
//      diff                  stage is pre-checked without the by-design fatal_assert so only code after that
//                            check is exercised.
//   4  user message          bytes parsed as ClientBuffers::UserMessage and applied with UserStream::apply_string.
// Caps: input at most 64 KiB; decompressed output is bounded by mosh's own 4 MiB buffer.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <clocale>
#include <string>
#include <vector>
#include <zlib.h>

#include "compressor.h"
#include "completeterminal.h"
#include "transportfragment.h"
#include "user.h"
#include "hostinput.pb.h"
#include "userinput.pb.h"
#include "transportinstruction.pb.h"

using namespace Network;

static void fail(const char *what) {
  fprintf(stderr, "mosh-fragment invariant failed: %s\n", what);
  abort();
}

// Same reason as in mosh_terminal.cc: mosh only runs in a UTF-8 locale.
extern "C" int LLVMFuzzerInitialize(int *, char ***) {
  if (!setlocale(LC_ALL, "C.UTF-8") && !setlocale(LC_ALL, "en_US.UTF-8")) {
    fprintf(stderr, "mosh-fragment: no UTF-8 locale available\n");
    abort();
  }
  return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
  if (size < 1 || size > 65536) return 0;
  const uint8_t mode = data[0] % 5;
  const std::string body(reinterpret_cast<const char *>(data) + 1, size - 1);

  switch (mode) {
  case 0: {
    if (body.size() < Fragment::frag_header_len) return 0;
    Fragment f(body);
    Fragment again(f.tostring());
    if (!(again == f)) fail("Fragment tostring/parse round trip");
    return 0;
  }
  case 1: {
    FragmentAssembly assembly;
    size_t i = 0;
    int records = 0;
    while (i + 2 <= body.size() && records < 32) {
      const size_t len = (static_cast<uint8_t>(body[i]) << 8) | static_cast<uint8_t>(body[i + 1]);
      i += 2;
      if (len < Fragment::frag_header_len || i + len > body.size()) break;
      Fragment f(body.substr(i, len));
      i += len;
      records++;
      (void)assembly.add_fragment(f);
    }
    return 0;
  }
  case 2: {
    if (body.size() < 3) return 0;
    const size_t mtu = 64 + ((static_cast<uint8_t>(body[0]) << 8) | static_cast<uint8_t>(body[1])) % 1400;
    TransportBuffers::Instruction inst;
    if (!inst.ParseFromString(body.substr(2))) return 0;
    Fragmenter fragmenter;
    std::vector<Fragment> frags = fragmenter.make_fragments(inst, mtu);
    if (frags.empty()) fail("no fragments");
    FragmentAssembly assembly;
    bool done = false;
    const size_t n = frags.size();
    const size_t start = static_cast<uint8_t>(body[0]) % n;
    for (size_t k = 0; k < n; k++) {
      Fragment f = frags[(start + k) % n];
      if (k == 1) { Fragment dup = f; (void)assembly.add_fragment(dup); }
      done = assembly.add_fragment(f);
    }
    if (!done) fail("assembly incomplete after all fragments");
    TransportBuffers::Instruction out = assembly.get_assembly();
    if (out.SerializeAsString() != inst.SerializeAsString()) fail("reassembled instruction differs");
    return 0;
  }
  case 3: {
    std::vector<unsigned char> buf(2048 * 2048);
    uLongf len = buf.size();
    if (uncompress(buf.data(), &len, reinterpret_cast<const unsigned char *>(body.data()), body.size()) != Z_OK) return 0;
    const std::string raw = Network::get_compressor().uncompress_str(body);
    TransportBuffers::Instruction inst;
    if (!inst.ParseFromString(raw)) return 0;
    if (!inst.has_diff()) return 0;
    HostBuffers::HostMessage probe;
    if (!probe.ParseFromString(inst.diff())) return 0;
    Terminal::Complete terminal(80, 24);
    terminal.apply_string(inst.diff());
    return 0;
  }
  default: {
    ClientBuffers::UserMessage probe;
    if (!probe.ParseFromString(body)) return 0;
    UserStream stream;
    stream.apply_string(body);
    return 0;
  }
  }
}
