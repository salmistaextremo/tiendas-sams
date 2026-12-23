/** Tailwind v3.4.17 — build local del prototipo visual (sin CDN en producción). */
module.exports = {
  content: ['./prototipo.html'],
  theme: {
    extend: {
      colors: {
        brand: {
          bg: '#fcfbf8',
          surface: '#ffffff',
          ink: '#111111',
          muted: '#7a7a7a',
          border: '#f0f0f0',
          yellow: '#ffea61',
          yellowDark: '#f2d94e',
          soft: '#f5f3ec',
          danger: '#ef4444',
          success: '#22c55e',
        },
      },
      fontFamily: {
        sans: ['Roboto', 'sans-serif'],
        display: ['"Playfair Display"', 'serif'],
      },
    },
  },
  plugins: [],
};
