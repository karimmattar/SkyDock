#ifndef SKYDOCK_MEDIA_BRIDGE_H
#define SKYDOCK_MEDIA_BRIDGE_H

/// Entry point invoked by the bundled Perl loader (`media-bridge.pl`) via DynaLoader.
///
/// The signature matches a Perl XSUB (`void xs(PerlInterpreter*, CV*)`); both arguments are
/// ignored. The command is read from the `SKYDOCK_BRIDGE_COMMAND` environment variable:
///   - "stream": print one JSON line per Now Playing change; accept commands on stdin
///               ("cmd <id>", "seek <seconds>"); exit when stdin closes.
///   - "test":   exit 0 if MediaRemote is usable from this process, non-zero otherwise.
/// This function never returns.
void skydock_bridge_main(void *interpreter, void *cv);

#endif
