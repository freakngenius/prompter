# Install Prompter on your iPhone or iPad, step by step

Prompter is not on the App Store. You build it on a Mac and put it on your own device. It takes
about 20 minutes the first time.

You need:

- a Mac with Xcode 16 or newer (this was built and tested with Xcode 26)
- an iPhone or iPad on iOS 17 or newer, and its cable
- an Apple ID. A free one works.

## 1. Get Xcode

Open the App Store on your Mac, search for **Xcode**, and install it. It is large, so give it
time. Open it once and let it finish installing its components.

## 2. Download Prompter

On the GitHub page press the green **Code** button, then **Download ZIP**. Unzip it. You get a
folder called `prompter-main`. (If you use git: `git clone` the repository instead.)

## 3. Add your Apple ID to Xcode

In Xcode choose **Xcode › Settings › Accounts**, press **+**, pick **Apple Account**, and sign in.

## 4. Give the app your own identifier

Apple needs every app to have an identifier nobody else uses.

1. Double-click `Prompter.xcodeproj` in the folder. Xcode opens it.
2. In the left column click the blue **Prompter** at the very top.
3. Under **Targets** click **Prompter**, then the **Signing & Capabilities** tab.
4. Tick **Automatically manage signing** and pick your name under **Team**.
5. Change **Bundle Identifier** from `com.example.prompter` to something of your own, such as
   `com.yourname.prompter`.

## 5. Get the phone ready

1. Plug the iPhone or iPad into the Mac with a cable and unlock it. Tap **Trust** if it asks.
2. On the device open **Settings › Privacy & Security › Developer Mode** and turn it on. The
   device restarts; tap **Turn On** when it asks. The switch only appears after the device has
   been plugged into the Mac with Xcode open.

## 6. Put the app on the device

At the top of the Xcode window, click the device menu and choose your iPhone or iPad. Press the
**Run** button (the triangle) or Command-R. The first build takes a minute or two. Before the
very first build Xcode may spend a few minutes preparing the device. Keep the device unlocked.

## 7. Trust yourself as a developer

The first time, iOS refuses to open the app. On the device open
**Settings › General › VPN & Device Management**, tap your Apple ID under **Developer App**, and
tap **Trust**. The device needs internet for this. Then open Prompter.

## 8. Allow the camera, microphone and speech

Prompter asks for the camera, the microphone and speech recognition the first time you use each.
Speech is recognised on the device.

## Good to know

- **A free Apple ID signs the app for 7 days.** After that it says it is no longer available.
  Plug the device in and press Run again; your scripts stay. A paid Apple Developer Program
  membership (99 USD a year) makes each install last about a year.
- **Terminal instead of Xcode:** after step 4, `Scripts/install-device.sh iphone` (or `ipad`)
  builds, installs and opens the app.
- **iPad under teleprompter glass, driven from the Mac:** see "Mac remote" in `README.md`.
- **Something failed?** Read the red message in Xcode first. The usual causes are a locked
  device, Developer Mode off, or an identifier somebody else already uses.
