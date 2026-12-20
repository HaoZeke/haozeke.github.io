# Exercises 9M1 and 9M2. Compare posterior means by quadrature.
source("data.R")
rugged <- read_example("rugged")
print(table(rugged$cont_africa[complete.cases(rugged)]))

d <- subset(rugged, is.finite(log(rgdppc_2000)) & is.finite(rugged) &
              !is.na(cont_africa))
d$y <- log(d$rgdppc_2000) / mean(log(d$rgdppc_2000))
d$x <- d$rugged / max(d$rugged) - 0.215
d$cid <- ifelse(d$cont_africa == 1, 1L, 2L)
print(table(d$cid))
stopifnot(identical(as.integer(table(d$cid)), c(49L, 121L)))
groups <- split(d, d$cid)
fits <- lapply(groups, function(g) lm(y ~ x, g))
print(round(sapply(fits, coef), 4))

# Conditional on sigma, the coefficients are Gaussian. With an
# exponential prior on the slope the Gaussian is truncated at zero.
# Terms independent of sigma cancel when normalising each model.
conditional <- function(g, sigma, positive) {
    X <- cbind(1, g$x)
    prior <- diag(c(100, if (positive) 0 else 1 / 0.3^2))
    Q <- crossprod(X) / sigma^2 + prior
    h <- crossprod(X, g$y) / sigma^2 + c(100, if (positive) -0.3 else 0)
    V <- solve(Q)
    m <- V %*% h
    lp <- -nrow(X) * log(sigma) - 0.5 * log(det(Q)) -
        0.5 * (sum(g$y^2) / sigma^2 - sum(m * h))
    if (positive) {
        sd <- sqrt(V[2, 2])
        z <- m[2] / sd
        retained <- pnorm(z, log.p = TRUE)
        lp <- lp + retained
        m[2] <- m[2] + sd * exp(dnorm(z, log = TRUE) - retained)
    }
    c(lp, m[2])
}

integrate_groups <- function(n, positive = FALSE, uniform = FALSE) {
    sigma <- seq(0.025, 0.5, length.out = n)
    values <- lapply(groups, function(g) {
        vapply(sigma, function(s) conditional(g, s, positive), numeric(2))
    })
    # A single residual standard deviation is shared by both groups.
    lp <- Reduce("+", lapply(values, function(x) x[1, ]))
    if (!uniform) lp <- lp - sigma
    w <- exp(lp - max(lp))
    stopifnot(w[1] < 1e-12, w[n] < 1e-12)
    slopes <- vapply(values, function(x) weighted.mean(x[2, ], w), numeric(1))
    c(sigma = weighted.mean(sigma, w), slopes)
}

compare <- function(n) {
    rbind(uniform_sigma = integrate_groups(n, uniform = TRUE),
          exponential_sigma = integrate_groups(n),
          positive_slopes = integrate_groups(n, positive = TRUE))
}
estimates <- compare(1001)
stopifnot(max(abs(estimates - compare(501))) < 1e-7)
print(round(estimates, 5))
