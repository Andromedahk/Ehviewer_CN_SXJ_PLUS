# Universal Link 部署说明

应用侧已在 AppShell/EhViewer.entitlements 声明以下关联域名：

- e-hentai.org
- exhentai.org
- lofi.e-hentai.org

正式域名还必须通过 HTTPS 提供 /.well-known/apple-app-site-association，并将 appID 替换为实际 Team ID 与 Bundle ID：

~~~json
{
  "applinks": {
    "details": [
      {
        "appIDs": ["TEAM_ID.org.ehviewer.ios"],
        "components": [
          { "/": "/g/*" },
          { "/": "/mpv/*" },
          { "/": "/s/*" },
          { "/": "/uploader/*" },
          { "/": "/tag/*" },
          { "/": "/" }
        ]
      }
    ]
  }
}
~~~

AASA 文件不要带 .json 后缀，不要发生重定向，响应类型应为 application/json。未配置 AASA 时，网页仍可通过 ehviewer:// 自定义 URL 打开应用，但系统不会把普通 HTTPS 链接自动交给应用。
