# Data distributed with Statistical Rethinking, second edition.
read_example <- function(name) {
    base <- "https://raw.githubusercontent.com/rmcelreath/rethinking/2.13/data/"
    path <- paste0(name, ".csv")
    if (!file.exists(path)) path <- paste0(base, path)
    read.csv(path, sep = ";", na.strings = c("", "NA"))
}
