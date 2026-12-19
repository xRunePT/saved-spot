# Saved Spot

A [VISE](https://github.com/letilav0/VISE) Luau mod for GTA VI story mode. When you load a save, you start
exactly where you were when the save was made, facing the same way, instead of at the safehouse.

## What it does

- **Your exact spot.** While you play, the mod writes your position into the story save every 2 seconds, if
  you moved. Manual saves and autosaves both carry it. When you load a save, it waits for the game to finish
  placing you, loads the world at your spot, and moves you there.
- **Your car.** On load, the game parks Jason's and Lucia's cars at the safehouse. The mod asks the game which
  one belongs to the character you are loading as. It brings that car with you and parks it at the side of the
  nearest road. If you saved while driving, you are put back in the driver's seat.
- **Never indoors.** If you saved inside a building, the car is parked at a road outside. If there is no
  road nearby, it stays where the game parked it.
- **Camera.** After the move, the camera snaps to you straight away instead of staying at the old spot.

The mod leaves you where the game put you when:
- the save was made during a story mission, or a mission is running after the load;
- the game already put you within 15 m of your spot, e.g. after sleeping at the safehouse;
- the save was made before you installed the mod. It has no spot yet, so the mod waits for your next save.

Read the Important Notes section below for more info.

## Requirements

- GTA VI **1.0.2.1**: the natives it uses are checked against that build.
- **VISE 0.6.0 or later**, with any runner VISE supports. It was tested with VISE 0.9.0 and the VODKA runner.

## Install

1. Install VISE first, and check it works: `vise.log` is written in the game folder when you launch.
2. Copy `saved_spot.luau` from this download into the game's VISE `scripts\` folder, next to
   your other `.luau` scripts.
3. Start the game and load a save. Play for a few seconds and save, so the save gets a spot. From then on,
   loading that save brings you back to it.

To uninstall, delete `scripts\saved_spot.luau`.

## Important Notes

- Car spawning is a hit or miss, it should spawn if you have driven your personal vehicle before. But sometimes
  it might not work or give you Jason's car on Lucia for example. I suggest using the Scooter Bros app as normal 
  when the mod refuses to spawn your vehicle.
- The car might spawn on top of some obstacles in some rare cases, it should never spawn inside buildings.
- As soon as you get control of your character, the camera should snap to your location. 
  If you still see the game's default location, press any button or move the camera and it should fix itself.

## Logs and bug reports

Everything the mod does goes into `vise.log` in the game folder, on lines starting with `saved_spot:`. For
example:
- where the game placed you, and how far you were moved;
- which cars it found at the safehouse, and whose the game says each one is;
- where your car was parked.

`vise.log` is rewritten on each launch. If something goes wrong, copy the `saved_spot:` lines from that
session into your issue.

## Credits

- Built on [VISE](https://github.com/letilav0/VISE) (VI Script Extender) and its GTA VI 1.0.2.1 native map.
- Made with the assistance of Anthropic's Claude Opus 5.5.

## Licence

MIT. See [LICENSE](LICENSE).
