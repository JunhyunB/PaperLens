/* The app's own words on its pages. They are written in English; the app hands over the ones of its language by
   that English (window.PL_WORDS, see UILanguage.pageWords). %1, %2 are values. */
window.PLText = function (text) {
  const values = arguments, words = window.PL_WORDS || {};
  return (words[text] || text).replace(/%(\d)/g, function (_, n) { return values[+n]; });
};
