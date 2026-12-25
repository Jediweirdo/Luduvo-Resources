# Jedi's Luduvo Resources (Merry Christmas!)
Luduvo stuff that others might find neat

Since this is a personal project, all pretenses of trying in this readme have been thrown out the window

## Luduvo-adjacent tools

These aren't made in Luduvo's scripting API, but they were made with Luduvo in mind so I'll put them here

### Roblox & Blender -> Luduvo Animation Exporter

Did you know that Luduvo supports native animation? But only with special r6 rigs... Well, this converts the rigs for you. Check it out here:
https://luduvo-animation-exporter.jediweirdo.workers.dev/

## Plugins (all broken in Luduvo 58+)

### Character Spawner

It spawns user avatars for you to use in your game after like 2 minutes prep time. Requires you to go fetch the data yourself though from https://luduvo-manifest.jediweirdo.workers.dev/ unless you don't want accessories to work.

I really should not have needed 2 plugins and a website to make this, but that's how the cookie crumbles. TL;DR version of the code in TutorialCode, Library-ready code in the runtime folder, and make sure one of those two things makes its way to your autorun folder alongside an export of your registered characters. I will add a better way to store characters between sessions later.

If you want better instructions, play the tutorial command. It'll give you everything you need.

### Instance Serializer

Plugins aren't allowed to make prefabs. ctx.Edit sucks. Grass is green. So this is my workaround for it in case anyone might need the tech that I did to make complex and intricate plugins such as character spawner. Note that that plugin in particular is an almalgamation of my code and an AI agent that generated a switch case to handle every single component in Luduvo history.

It works ok, but ctx.Edit still sucks so there's a lot of components that are not exportable due to random middle fingers indube to you by the big man himself. The process of making this has really reminded me how messy components can be in Luduvo.

## Shaders

### Rainbow Outliner

This shader outlines objects with a rainbow color gradient that can be rotated via some looping luau code and parameter editing. It also comes with an auto-applier that's supposed to apply the shader to all tagged objects in the scene automatically but it doesn't work well. Since API 58 made it so you don't need to give it an ID to define a new material, the code is CONSIDERABLY less hacky! Thank you Igor

### Mirror (useless in Luduvo 58+)

It's a Mirror! But useless! Because it only reflects the skybox! I make it in 30 mintues! Because I didn't know what I was doing! I still don't know what I'm doing! Why am I ending every sentence with an exclamation mark?! I don't know!

### Material-Based Outliner (broken in Luduvo 58+)

So, a problem with using the Outliner shader library Luduvo gives is that there is no way to make it not fade depending on the transparency of the object. The solution? Reimplement the outliner as a sepraate material that you slap on top of the object! Its currently broken because r58 changed a bunch of stuff, but it worked wonders when it was alive for 3 days lol.

I'll get around to fixing it one day

## Components

### Health

I made this on a whim at the beginning of r58, since literally none of the core libraries outside the bare minimum absolute essentials (the menu and chat) got rewritten in the new API. r59 has since reintroduced it, so yipee

### Seat2 (the sequel)

But what they HAVEN'T reintroduced was seats. Still missing to this day. It's pretty easy to make too, so idk what the holdup was on this one

Called Seat2 because they still have "Seat" reserved in the engine despite it not working at all

### BirdEyeLens

Ever wanted a camera that watched the player from afar? This is the component for you! While the default is a top down bird's eye view, you can easily make it a 2D side view camera too just by adjusting the pitch setting to be `math.rad(-90)`. It also comes with customizable settings for distance, field of view, locking zoom/orbit INDEPENDENTLY, and more!

### State

Pretty proud of this one. It's a general-purpose hierarical state machine! Create new parent and substates, listen for when states enter and exit, enable/disable states, delete states, and even bind inputs to activate them! All state-related cleanup (including InputAction when you define a scope) is handled for you and is triggered when you remove the component. Also comes with proper syncing/replication across the client and server for server-owned objects! Use .fromReplicated on the client and the State machine will handle all the actual networking.
