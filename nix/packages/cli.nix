# mz0380-cli plus its helper libraries.
#
# Layout of the output:
#   $out/lib/mz0380/mz0380-cli.sh        the real CLI
#   $out/lib/mz0380/mz0380-*-lib.sh      helpers it sources
#   $out/bin/mz0380-cli                  wrapper, sets MZ0380_LIB_DIR=$out/lib/mz0380
#   $out/bin/capture-card-cli            symlink to mz0380-cli (optional)
#
# The CLI finds its helpers either through MZ0380_LIB_DIR or next to its own
# (resolved) path; both point at $out/lib/mz0380 here.
{
  lib,
  stdenvNoCC,
  makeWrapper,
  withAlias ? true,
}:

stdenvNoCC.mkDerivation {
  pname = "mz0380-cli";
  version = lib.fileContents ../../version;

  src = ../../scripts;
  nativeBuildInputs = [ makeWrapper ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 mz0380-cli.sh "$out/lib/mz0380/mz0380-cli.sh"
    for f in mz0380-card-lib.sh mz0380-dkms-lib.sh mz0380-uninstall-lib.sh; do
      if [ -f "$f" ]; then
        install -Dm755 "$f" "$out/lib/mz0380/$f"
      fi
    done

    makeWrapper "$out/lib/mz0380/mz0380-cli.sh" "$out/bin/mz0380-cli" \
      --set MZ0380_LIB_DIR "$out/lib/mz0380"
  ''
  + lib.optionalString withAlias ''
    ln -s mz0380-cli "$out/bin/capture-card-cli"
  ''
  + ''
    runHook postInstall
  '';

  meta = {
    description = "Management CLI for the mz0380 (Elgato 4K60 Pro MK.1) driver";
    homepage = "https://github.com/Nakildias/mz0380";
    license = lib.licenses.gpl2Plus;
    mainProgram = "mz0380-cli";
    platforms = lib.platforms.linux;
  };
}
