{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule rec {
  pname = "grafana-tui";
  version = "0.2.0";

  src = fetchFromGitHub {
    owner = "lovromazgon";
    repo = "grafana-tui";
    rev = "v${version}";
    hash = "sha256-F1A/ZhmwZohaTE7lGJwoVa3IdH+8K+Vm4/9+eEUp9pI=";
  };

  vendorHash = "sha256-M0uN/qeUyB4OTLqEUSz1ofPnL6EFQhEn++/AZIg0sSg=";

  subPackages = [ "cmd/grafana-tui" ];

  meta = {
    description = "Browse Grafana dashboards in the terminal";
    homepage = "https://github.com/lovromazgon/grafana-tui";
    license = lib.licenses.mit;
    mainProgram = "grafana-tui";
    platforms = lib.platforms.linux;
  };
}
