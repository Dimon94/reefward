package main

import (
	_ "embed"
	"log"
	"os"

	"github.com/Dimon94/kitmesh/internal/app"
	"github.com/Dimon94/kitmesh/internal/personal"
	"github.com/egoist/mygo"
	"github.com/egoist/mygo/ui"
)

//go:embed icon.png
var iconPNG []byte

func main() {
	home, err := os.UserHomeDir()
	if err != nil {
		log.Fatal("无法定位个人目录。请检查用户环境后重启 KitMesh。", err)
	}
	config, err := os.UserConfigDir()
	if err != nil {
		log.Fatal("无法定位用户配置目录。请检查用户环境后重启 KitMesh。", err)
	}
	icon, err := ui.DecodeBitmap(iconPNG)
	if err != nil {
		log.Fatal(err)
	}
	mygo.App.SetName("KitMesh")
	mygo.App.OnWindowAllClosed(mygo.App.Quit)
	mygo.App.WhenReady(func() {
		a := app.Open(personal.Locations{Home: home, ConfigDir: config})
		mygo.NewWindow(mygo.WindowOptions{
			Title: "KitMesh", Width: 940, Height: 720, MinWidth: 540, MinHeight: 360,
			Content: ui.View(func() { mainWindow(a, icon) }),
		})
	})
	if err := mygo.App.Run(); err != nil {
		log.Fatal(err)
	}
}
