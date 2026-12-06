{
  description = "glyph: Git in Neovim";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ];
      godaSrc = builtins.fetchTarball {
        url = "https://api.github.com/repos/Shougo/goda.vim/tarball/dbaf180e128608146ab0e4176860b5f7ed15a90e";
        sha256 = "sha256-O/DGGOWdCVQSFoZ2KH0WYALdYpQ3AUvuwv+UoRkx4Zw=";
      };
    in {
      packages = nixpkgs.lib.genAttrs systems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          goda = pkgs.vimUtils.buildVimPlugin {
            pname = "goda.vim";
            version = "0.12.0";
            src = godaSrc;
          };
          cli = pkgs.buildGoModule {
            pname = "glyph-cli";
            version = "0.1.0-dev";
            src = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = pkgs.lib.fileset.unions [ ./cmd ./go.mod ./go.sum ];
            };
            vendorHash = "sha256-Vsak5NCcsSBGb1aMArlwPrNR3QKN7XW7p6yyayQ0mh4=";
            subPackages = [ "cmd/glyph" ];
            nativeCheckInputs = [ pkgs.git ];
            env.CGO_ENABLED = "0";
          };
          glyph = pkgs.vimUtils.buildVimPlugin {
            pname = "glyph";
            version = "0.1.0-dev";
            src = pkgs.lib.fileset.toSource {
              root = ./.;
              fileset = pkgs.lib.fileset.unions [ ./autoload ./lua ./bin ];
            };
            dependencies = [ goda ];
            postPatch = ''
              substituteInPlace autoload/glyph.vim \
                --replace-fail "let s:bundled_binary = 'glyph'" \
                  "let s:bundled_binary = '${cli}/bin/glyph'"
            '';
          };
        in { inherit glyph; default = glyph; });
    };
}
