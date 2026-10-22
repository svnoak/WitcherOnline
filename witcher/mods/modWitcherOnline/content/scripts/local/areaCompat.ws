// Witcher Online — Remastered area API compatibility.
// The Remaster removed the script-side area helpers (areaTypes.ws) and made
// CCommonMapManager.GetCurrentArea() return a name ('AN_NMLandNovigrad', ...)
// instead of an EAreaName value. The mod keeps the classic EAreaName int
// values on the network wire, so these helpers convert at the boundaries.
// AN_Velen/AN_Bob/AN_Island_of_Myst/AN_Spiral may no longer exist as enum
// constants, so their classic numeric values (9/11/6/7) are used directly.

// Restores the 4.04 vanilla function (deleted in Remastered) so existing
// call sites keep compiling. Returns the classic world/region string.
function AreaTypeToName( type : EAreaName ) : string
{
	switch((int)type)
	{
		case 1:  return "novigrad";
		case 2:  return "skellige";
		case 3:  return "kaer_morhen";
		case 4:  return "prolog_village";
		case 5:  return "wyzima_castle";
		case 6:  return "island_of_mist";
		case 7:  return "spiral";
		case 8:  return "prolog_village_winter";
		case 9:  return "no_mans_land";
		case 11: return "bob";
		default: return "";
	}
}

// Remastered area name -> classic EAreaName value.
function WO_AreaNameToType( areaName : name ) : EAreaName
{
	switch(areaName)
	{
		case 'AN_NMLandNovigrad':          return AN_NMLandNovigrad;
		case 'AN_Skellige_ArdSkellig':     return AN_Skellige_ArdSkellig;
		case 'AN_Kaer_Morhen':             return AN_Kaer_Morhen;
		case 'AN_Prologue_Village':        return AN_Prologue_Village;
		case 'AN_Wyzima':                  return AN_Wyzima;
		case 'AN_Island_of_Myst':          return (EAreaName)6;
		case 'AN_Spiral':                  return (EAreaName)7;
		case 'AN_Prologue_Village_Winter': return AN_Prologue_Village_Winter;
		case 'AN_Velen':                   return (EAreaName)9;
		case 'AN_Bob':                     return (EAreaName)11;
		case 'AN_Dlc_Bob':                 return (EAreaName)11;
		default:                           return AN_Undefined;
	}
}

// Classic EAreaName value -> Remastered area name.
function WO_AreaTypeToAreaName( type : EAreaName ) : name
{
	switch((int)type)
	{
		case 1:  return 'AN_NMLandNovigrad';
		case 2:  return 'AN_Skellige_ArdSkellig';
		case 3:  return 'AN_Kaer_Morhen';
		case 4:  return 'AN_Prologue_Village';
		case 5:  return 'AN_Wyzima';
		case 6:  return 'AN_Island_of_Myst';
		case 7:  return 'AN_Spiral';
		case 8:  return 'AN_Prologue_Village_Winter';
		case 9:  return 'AN_Velen';
		case 11: return 'AN_Bob';
		default: return 'AN_Undefined';
	}
}
