# The FIPS provider module only, built from the pristine upstream tarball the
# way its security policy describes (`./Configure enable-fips && make`). It is
# loaded by nixpkgs' (newer) OpenSSL at runtime.
{
  lib,
  stdenv,
  fetchurl,
  perl,
  version,
  hash,
}:
stdenv.mkDerivation {
  pname = "openssl-fips-provider";
  inherit version;

  src = fetchurl {
    url = "https://github.com/openssl/openssl/releases/download/openssl-${version}/openssl-${version}.tar.gz";
    inherit hash;
  };

  nativeBuildInputs = [ perl ];

  configurePhase = ''
    runHook preConfigure
    patchShebangs Configure config util
    ./Configure enable-fips linux-x86_64
    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    make -j$NIX_BUILD_CORES build_generated
    make -j$NIX_BUILD_CORES providers/fips.so providers/fipsmodule.cnf
    runHook postBuild
  '';

  # `make test` would be the upstream KATs; the self-tests also run at every load.
  installPhase = ''
    runHook preInstall
    install -Dm555 providers/fips.so $out/lib/ossl-modules/fips.so
    install -Dm444 providers/fipsmodule.cnf $out/share/fipsmodule.cnf.reference
    runHook postInstall
  '';

  # The module's integrity MAC is computed over the file by `fipsinstall`, but
  # keep the binary exactly as built.
  dontStrip = true;
  dontPatchELF = true;

  meta.platforms = [ "x86_64-linux" ];
}
