#pragma once

// Keeps the game running when its window loses focus, while others are online
// (swallows the deactivation messages the engine would pause on). See FocusKeeper.cpp.
namespace wo_focus
{
	void Start(bool (*shouldKeepRunning)());
}
