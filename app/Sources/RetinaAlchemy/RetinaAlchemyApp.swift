import SwiftUI

// MARK: - 菜单栏应用入口
// AppModel 挂在 App 层：即使面板关闭，后台值守（自动解锁）也在工作

@main
struct RetinaAlchemyApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(model: model)
        } label: {
            Image(systemName: "display.2")
        }
        .menuBarExtraStyle(.window)
    }
}
