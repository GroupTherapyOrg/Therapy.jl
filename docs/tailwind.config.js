/** @type {import('tailwindcss').Config} */
module.exports = {
    content: [
        "./src/**/*.jl"
    ],
    darkMode: 'class',
    theme: {
        extend: {
            fontFamily: {
                sans: [
                    '-apple-system',
                    'BlinkMacSystemFont',
                    'SF Pro Display',
                    'SF Pro Text',
                    'Helvetica Neue',
                    'Inter',
                    'Segoe UI',
                    'Roboto',
                    'Arial',
                    'sans-serif'
                ],
                mono: [
                    'SF Mono',
                    'ui-monospace',
                    'JuliaMono',
                    'Fira Code',
                    'Menlo',
                    'Consolas',
                    'monospace'
                ]
            }
        }
    },
    plugins: [],
}
