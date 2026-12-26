# Smaller builds of the two largest programs in maintenance mode. Neither compiles C++, so a fleet
# that builds its own images does it in a minute or two.
{
  lib,
  runCommandCC,
  patchelf,
  nukeReferences,
  nix,
  nixos-facter,
  tailscale,
  getent,
  iproute2,
  iptables,
  stdenv,
}:
let
  # A package's main program with only the libraries it loads, in one place: not the packages they
  # are from, with all that those have and need. EXTRA adds to it before it is finished.
  withItsLibraries =
    p: extra:
    runCommandCC "${lib.getName p}-slim-${lib.getVersion p}"
      {
        nativeBuildInputs = [
          patchelf
          nukeReferences
        ];
        passthru = {
          pname = lib.getName p;
          version = lib.getVersion p;
        };
        meta = {
          inherit (p.meta) platforms;
          mainProgram = baseNameOf (lib.getExe p);
        };
      }
      ''
        mkdir -p $out/bin $out/lib
        name=$(basename ${lib.getExe p})
        exe=${lib.getExe p}
        # A script around it only adds systemd's tools to the PATH, where they are here already.
        if [ -e "$(dirname "$exe")/.$name-wrapped" ]; then exe=$(dirname "$exe")/.$name-wrapped; fi
        cp -L "$exe" $out/bin/$name
        chmod u+w $out/bin/$name
        ldd "$exe" | awk '$3 ~ "^/nix/store" { print $3; next } $1 ~ "^/nix/store" { print $1 }' |
          grep -v '^${stdenv.cc.libc}/' | while read -r so; do
          cp -L --no-preserve=mode "$so" $out/lib/
        done
        ${extra}
        for f in $out/bin/$name $out/lib/*.so*; do
          # Some name a library by its full path.
          for n in $(patchelf --print-needed "$f" | grep '^/' | grep -v '^${stdenv.cc.libc}/' || true); do
            patchelf --replace-needed "$n" "$(basename "$n")" "$f"
          done
          # libc itself stays where it is: a program and its libc belong together.
          patchelf --set-rpath $out/lib:${stdenv.cc.libc}/lib "$f"
          strip --strip-unneeded "$f" || true
        done
        # What the libraries say about where they came from is not needed.
        find $out -type f -exec nuke-refs -e $out -e ${stdenv.cc.libc} {} +
        $out/bin/$name ${if lib.getName p == "nix" then "--version" else "--help"} >/dev/null
      '';
in
{
  # Nix with the libraries it loads in one place. One of them, ICU, comes with 33 MB of data about
  # the world's languages, which nothing here ever reads: an empty table takes its place.
  nix = withItsLibraries nix ''
    for l in ${nix}/bin/*; do
      [ "$(basename $l)" = nix ] || ln -s nix $out/bin/$(basename $l)
    done
    ln -s bin $out/libexec
    for d in lib/systemd lib/tmpfiles.d; do
      if [ -d ${nix}/$d ]; then cp -rL --no-preserve=mode ${nix}/$d $out/lib/; fi
    done
    find $out/lib/systemd $out/lib/tmpfiles.d -type f -exec sed -i "s|${nix}|$out|g" {} +
    for icu in $out/lib/libicudata.so.*; do
      v=''${icu##*.}
      echo "const struct { unsigned short size; unsigned char m1, m2; unsigned short isize, r; unsigned char e, c, u, x; unsigned char fmt[4], ver[4], data[4]; int n; } icudt''${v}_dat =
        { 32, 0xda, 0x27, 20, 0, 0, 0, 2, 0, {'T','o','C','P'}, {1,0,0,0}, {0,0,0,0}, 0 };" > icu.c
      rm "$icu"
      $CC -shared -fPIC -Wl,-soname,"$(basename "$icu")" -o "$icu" icu.c
    done
  '';

  # Reads the hardware. By itself it brings a second systemd along, for one library.
  nixos-facter = withItsLibraries nixos-facter "";

  # Tailscale without what a machine in maintenance mode does not do. Kept: joining with a key,
  # direct connections (DERP too), DNS, its SSH, and `tailscale status`.
  tailscale = tailscale.overrideAttrs (o: {
    pname = "tailscale-slim";
    outputs = [ "out" ];
    subPackages = [ "cmd/tailscaled" ];
    tags =
      o.tags
      ++ map (t: "ts_omit_${t}") [
        "ace"
        "acme"
        "appconnectors"
        "aws"
        "bird"
        "capture"
        "clientupdate"
        "completion"
        "completion_scripts"
        "conn25"
        "debugeventbus"
        "desktop_sessions"
        "doctor"
        "drive"
        "flashappliance"
        "identityfederation"
        "kube"
        "networkmanager"
        "oauthkey"
        "posture"
        "qrcodes"
        "relayserver"
        "serve"
        "synology"
        "systray"
        "taildrop"
        "tap"
        "tpm"
        "wakeonlan"
        "webbrowser"
        "webclient"
      ];
    postInstall = ''
      ln -s tailscaled $out/bin/tailscale
      wrapProgram $out/bin/tailscaled --prefix PATH : ${
        lib.makeBinPath [
          getent
          iproute2
          iptables
        ]
      }
      sed -i -e "s#/usr/sbin#$out/bin#" -e "/^EnvironmentFile/d" ./cmd/tailscaled/tailscaled.service
      substituteInPlace ./cmd/tailscaled/tailscale-wait-online.service --replace-fail "/usr/bin" "$out/bin"
      install -D -m0444 -t $out/lib/systemd/system ./cmd/tailscaled/{tailscaled.service,tailscale-online.target,tailscale-wait-online.service}
    '';
  });
}
