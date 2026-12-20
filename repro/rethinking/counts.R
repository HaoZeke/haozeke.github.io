# Exercises 11M5 and 11M8, 12H1 and 12H2.
source("data.R")
print(ppois(1, lambda = 0.5, lower.tail = FALSE))

# Use the same units for population on both sides of the comparison.
k <- read_example("Kline")
k$x <- as.numeric(scale(log(k$population)))
slope <- function(d, n) {
    a <- seq(0, 6, length.out = n)
    b <- seq(-2, 2, length.out = n)
    y <- d$total_tools
    lp <- outer(sum(y) * a + dnorm(a, 3, 0.5, log = TRUE),
                sum(y * d$x) * b + dnorm(b, 0, 0.2, log = TRUE), "+") -
        outer(exp(a), colSums(exp(outer(d$x, b))))
    w <- exp(lp - max(lp))
    stopifnot(max(w[c(1, n), ], w[, c(1, n)]) < 1e-10)
    w <- colSums(w)
    m <- weighted.mean(b, w)
    c(mean = m, sd = sqrt(weighted.mean((b - m)^2, w)))
}
compare <- function(n) {
    rbind(low = slope(subset(k, contact == "low"), n),
          low_without_Hawaii = slope(subset(k, contact == "low" & culture != "Hawaii"), n),
          high = slope(subset(k, contact == "high"), n))
}
estimates <- compare(401)
stopifnot(max(abs(estimates - compare(201))) < 1e-7)
print(round(estimates, 3))

# Compare the fitted means at the same observations. These are
# maximum likelihood estimates, independent of the simulations.
h <- read_example("Hurricanes")
h$z <- as.numeric(scale(h$femininity))
null <- glm(deaths ~ 1, data = h, family = poisson)
pois <- glm(deaths ~ z, data = h, family = poisson)
nb <- MASS::glm.nb(deaths ~ z, data = h)
print(c(n = nrow(h), mean = mean(h$deaths), variance = var(h$deaths)))
print(exp(coef(null)))
print(coef(summary(pois)))
print(coef(summary(nb)))
print(nb$theta)
print(c(df = pois$df.residual, pearson = sum(resid(pois, type = "pearson")^2)))
print(range(fitted(pois)))
rows <- data.frame(h[c("name", "deaths")], fitted = round(fitted(pois), 1))
errors <- order(abs(h$deaths - fitted(pois)))
print(rows[c(head(errors, 3), tail(errors, 3)), ])
print(exp(c(.24, .21, -.01, .44, .20, .28)))
