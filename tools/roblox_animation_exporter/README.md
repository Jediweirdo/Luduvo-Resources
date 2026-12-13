# Export Roblox R6 animations to Luduvo

Animate in Roblox Studio’s Animation Editor, then export the saved KeyframeSequence straight to a Luduvo project. The Roblox plugin reads the selected rig’s Motor6D offsets and the saved keyframes. A local Python helper retargets the clip to Luduvo’s stock seven-joint skeleton and writes a GLB.

## Install the Studio plugin

1. Download [LuduvoAnimationExporter.rbxm](./LuduvoAnimationExporter.rbxm) using GitHub’s **Download raw file** button.
2. In Roblox Studio, choose **Plugins → Plugins Folder**. Copy the .rbxm file into the folder it opens and restart Studio.
3. Open **Plugins → Export to Luduvo**.

## Start the helper

Keep the files in this folder together. With Python 3.10 or later, open a terminal here and run the following commands. Point the second command at the existing Luduvo project folder that contains project.json.

```cmd
python -m pip install -r requirements.txt
python serve.py "C:\path\to\your\LuduvoProject"
```

Leave the helper running. Copy the printed pairing code into the Studio plugin. Studio may ask permission for the plugin to reach 127.0.0.1. The helper receives only the selected rig’s offsets and clip data over loopback. The pairing code changes each time the helper starts. [Roblox Studio plugin HTTP permissions](https://create.roblox.com/docs/cloud-services/http-service#use-in-plugins)

## Export and play

1. In Roblox’s Animation Editor, save the animation as a KeyframeSequence. In Explorer, select both the original **R6 rig Model** and the saved **KeyframeSequence**. The saved sequence is usually under **ServerStorage → RBX_ANIMSAVES → your rig**. Use Ctrl-click on Windows or Command-click on macOS to select both. [Roblox Animation Editor](https://create.roblox.com/docs/animation/editor#save-an-animation)
2. Click **Export GLB**. The helper writes a file such as Luduvo_RunAnim.glb into the project folder. If a file with that name already exists, it adds a numbered suffix so you can keep both.
3. In Luduvo Studio’s **Assets** pane, right-click the generated GLB and choose **Import as Rig**. Check the relative path to the generated .ozz clip. The Roblox plugin also prints the expected path in Output.
4. Assign that path to an animation layer from a Luduvo server script once the character has an animator.

```luau
local animator = assert(character.Animator)
animator.Layers[Animation.FirstScriptLayer] = {
    Clip = "rigs/Luduvo_RunAnim/RunAnim.ozz",
    Weight = 1,
    Loop = true,
}
```

Use the actual path in your project and set Loop to match the clip. Both in-game playback and the test workflow use the stock platform files. [Luduvo Animator layers](https://docs.luduvo.com/reference/Animator/#layers)

## Supported animation data

The converter handles **R6 Motor6D rigs**, joint rotations, torso translation, and up to 16 named markers. It omits root motion, per-limb translation, and partial pose weights. It samples linear and constant segments at 60 FPS. For clips with other Roblox easing styles, restart the helper with --linearize to use a linear approximation. CurveAnimation and R15 require a separate conversion.

## Build the plugin from source

From this folder, use [Rojo](https://rojo.space/) to rebuild the installable model.

```cmd
rojo build plugin.project.json -o LuduvoAnimationExporter.rbxm
```
