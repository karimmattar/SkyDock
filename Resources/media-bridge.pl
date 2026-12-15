#!/usr/bin/perl
# SkyDock media bridge loader.
#
# macOS 15.4+ only lets Apple platform binaries read Now Playing information through
# MediaRemote. /usr/bin/perl is one, so SkyDock runs this script with it and loads the
# bundled libSkyDockMediaBridge.dylib into the Perl process. The dylib then streams
# JSON lines describing what is playing to stdout, and reads play/pause/next/seek
# commands from stdin. Nothing else is executed.
#
# Usage: /usr/bin/perl media-bridge.pl <absolute path to dylib> [stream|test]
#
# The dylib must be the one that ships next to this script in the same app bundle
# (SkyDock.app/Contents/Frameworks/libSkyDockMediaBridge.dylib for
# SkyDock.app/Contents/Resources/media-bridge.pl), so this script can't be used to load any
# other library into an Apple platform binary.

use strict;
use warnings;
use Cwd qw(abs_path);
use DynaLoader;
use File::Basename qw(dirname);

my $library = shift @ARGV or die "usage: media-bridge.pl <dylib> [stream|test]\n";
my $command = shift @ARGV || 'stream';
die "library path must be absolute\n" unless $library =~ m{^/};
die "unknown command\n" unless $command eq 'stream' || $command eq 'test';

my $script = abs_path($0) or die "can't locate the bridge script\n";
my $expected = abs_path(dirname($script) . '/../Frameworks/libSkyDockMediaBridge.dylib');
my $given = abs_path($library);
die "the bridge library must be the one bundled with this script\n"
    unless defined $expected && defined $given && $given eq $expected && -f $given;
my $mode = (stat $given)[2];
die "the bridge library must not be writable by other users\n" if ($mode & 0022);
$library = $given;

$ENV{SKYDOCK_BRIDGE_COMMAND} = $command;

my $handle = DynaLoader::dl_load_file($library, 0)
    or die "could not load bridge: " . (DynaLoader::dl_error() // 'unknown error') . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, 'skydock_bridge_main')
    || DynaLoader::dl_find_symbol($handle, '_skydock_bridge_main')
    or die "bridge entry point not found\n";
my $entry = DynaLoader::dl_install_xsub('SkyDock::Bridge::main', $symbol);

# Never returns: the bridge exits when the app closes its stdin.
&$entry();
exit 0;
