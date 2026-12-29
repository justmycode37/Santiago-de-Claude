// These sets also compile into the native apps. Labels must work before any asset or timetable loads.
const longDistance = ['IC', 'ICE', 'ICN', 'EC', 'IR', 'RJ', 'RJX', 'TGV', 'NJ', 'EN', 'PE', 'GEX', 'BEX', 'VAE', 'EXT'];
const fastRegional = ['RE', 'IRE', 'RB', 'TER'];
export const categories = {
  longDistance,
  fastRegional,
  train: [...longDistance, ...fastRegional, 'S', 'SN', 'R'],
  tram: ['T', 'TRAM', 'M'],
  boat: ['BAT', 'FAE', 'BAV'],
  cable: ['FUN', 'PB', 'GB', 'SL', 'LB', 'ASC'],
  joined: ['S', 'SN'],
  spaced: ['R', 'RE', 'IR', 'IC', 'EC', 'ICE'],
  unprefixed: ['B', 'T', 'BUS', 'TRAM'],
};
