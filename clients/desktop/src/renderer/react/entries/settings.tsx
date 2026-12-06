import '@radix-ui/themes/styles.css'
import '../settings/connectors.css'
import '../settings/devices.css'
import '../settings/join-conflicts.css'
import React from "react"
import {createRoot} from "react-dom/client"
import {DesktopTheme,ErrorBoundary} from "../theme"
import SettingsApp from "../settings"
createRoot(document.getElementById("root")!).render(<DesktopTheme transparent={false}><ErrorBoundary><SettingsApp/></ErrorBoundary></DesktopTheme>)
