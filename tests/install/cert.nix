# The certificate of the test's control server.
pkgs:
pkgs.runCommand "cert" { nativeBuildInputs = [ pkgs.openssl ]; } ''
  mkdir $out
  openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -out $out/cert.pem -keyout $out/key.pem \
    -subj /CN=control.test -addext subjectAltName=DNS:control.test
''
