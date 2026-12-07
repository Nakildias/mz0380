{
  lib,
  stdenv,
  kernel,
  kernelModuleMakeFlags,
}:

stdenv.mkDerivation {
  pname = "mz0380";
  version = lib.fileContents ../../version;

  enableParallelBuilding = true;
  strictDeps = true;
  __structuredAttrs = true;

  src = ../../.;
  nativeBuildInputs = kernel.moduleBuildDependencies;

  makeFlags = kernelModuleMakeFlags ++ [
    "KBUILD_DIR=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "INSTALL_MOD_PATH=${placeholder "out"}"
    "INSTALL_MOD_DIR=kernel/drivers/media/pci"
  ];

  installTargets = [ "modules_install" ];

  installFlags = [
    "-C"
    "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "M=$(PWD)/build"
  ];

  meta = {
    description = "Linux driver for the Elgato 4K60 Pro MK.1 capture card (YUAN MZ0380)";
    homepage = "https://github.com/Nakildias/mz0380";
    license = lib.licenses.gpl2Only;
    platforms = [ "x86_64-linux" ];
  };
}
