// The categorical palette shared by the charts and by the analytics page's
// stat cards, so a metric keeps the same colour in both places.
//
// It lives apart from Charts.tsx because a module that exports both components
// and plain values breaks React Fast Refresh: editing the palette would force a
// full reload instead of a hot update, and the lint rule
// (react-refresh/only-export-components) exists to catch exactly that.
export const CHART_COLORS = [
  '#4ee2d6', '#6c8cff', '#ffb020', '#ff6b6b',
  '#a879ff', '#2dd4a7', '#f78fb3', '#7bd3ff',
];
