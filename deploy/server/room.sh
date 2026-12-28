# The receiver and its independent disk check use the same limits.
free_gb() { echo $(($(df --output=avail -k "$1" | tail -1) / 1048576)); }
room() { (($(free_gb .) >= ${KANTE_FREE_GB:-3} && $(free_gb /) >= ${KANTE_FREE_GB:-8})); }
