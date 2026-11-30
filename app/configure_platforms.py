"""Run once after `flutter create`: adds the network permissions the app needs.

    flutter create --platforms=android,ios --org com.collabboard .
    python configure_platforms.py
"""

import os
import re

ROOT = os.path.dirname(os.path.abspath(__file__))


def patch_android():
    path = os.path.join(ROOT, "android", "app", "src", "main", "AndroidManifest.xml")
    if not os.path.exists(path):
        print("! Android manifest not found (did you run flutter create?)")
        return
    xml = open(path, encoding="utf-8").read()
    if "android.permission.INTERNET" in xml:
        print("= Android: INTERNET permission already present")
        return
    # Release builds need this, or every socket connection fails.
    xml = re.sub(r"(<manifest[^>]*>)",
                 r'\1\n    <uses-permission android:name="android.permission.INTERNET" />',
                 xml, count=1)
    open(path, "w", encoding="utf-8").write(xml)
    print("+ Android: added INTERNET permission")


def patch_ios():
    path = os.path.join(ROOT, "ios", "Runner", "Info.plist")
    if not os.path.exists(path):
        print("! iOS Info.plist not found (did you run flutter create with ios?)")
        return
    plist = open(path, encoding="utf-8").read()
    if "NSLocalNetworkUsageDescription" in plist:
        print("= iOS: local network description already present")
        return
    # iOS 14+ asks the user before an app talks to devices on the local Wi-Fi.
    entry = ("\t<key>NSLocalNetworkUsageDescription</key>\n"
             "\t<string>CollabBoard connects to the whiteboard server on your network.</string>\n")
    idx = plist.rfind("</dict>")
    plist = plist[:idx] + entry + plist[idx:]
    open(path, "w", encoding="utf-8").write(plist)
    print("+ iOS: added local network usage description")


def remove_default_test():
    path = os.path.join(ROOT, "test", "widget_test.dart")
    if os.path.exists(path) and "MyApp" in open(path, encoding="utf-8").read():
        os.remove(path)
        print("- removed default counter-app test")


if __name__ == "__main__":
    patch_android()
    patch_ios()
    remove_default_test()
    print("Done. Now run:  flutter run")
