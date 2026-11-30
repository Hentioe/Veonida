with import <nixpkgs> { };

let
  # 本地开发所需工具
  nativeTools = [
    pkg-config # 系统库搜索
  ];
  # 运行时所需库
  runtimeLibs = [
    noto-fonts-cjk-sans # 字体
    gsettings-desktop-schemas # 桌面 GSettings schema 数据
    gtk4 # GTK4 应用与 glib-2.0 GSettings schema 的运行时环境
  ];
in
mkShell {
  packages = nativeTools ++ runtimeLibs;
  buildInputs = [ ];

  # 告诉 GLib/GSettings 去哪里读取 schema，nanoui 的原生 GTK4 文件选择器需要此变量。
  # 缺少它会让 GTK4 找不到 org.gtk.gtk4.Settings.FileChooser。
  GSETTINGS_SCHEMA_DIR = pkgs.lib.concatStringsSep ":" ([
    "${gtk4}/share/gsettings-schemas/gtk4-${gtk4.version}/glib-2.0/schemas"
    "${gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-${gsettings-desktop-schemas.version}/glib-2.0/schemas"
  ]);
  # nanoui 加载 GTK/WebKitGTK 使用 dlopen 在运行时，因此它们必须在动态链接器的搜索路径上。
  LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath ([
    gtk4
    webkitgtk_6_0
  ]);
}
