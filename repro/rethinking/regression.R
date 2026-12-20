# The same columns can describe a model in several ways (5E4).
g <- diag(4)
A <- g[, 1]
B <- g[, 2]
C <- g[, 3]
D <- g[, 4]
design <- list(cbind(1, A, B, D), cbind(1, A, B, C, D),
               cbind(1, A, C, D), g, cbind(1 - B - C - D, B, C, D))
rank <- vapply(design, function(m) qr(m)$rank, integer(1))
columns <- vapply(design, ncol, integer(1))
print(rbind(rank, columns))
stopifnot(all(rank == 4), all(columns == c(4, 5, 4, 4, 4)))
mu <- c(2, -5, 3, 7)
for (m in design[-2]) {
    stopifnot(max(abs(m %*% solve(m, mu) - mu)) < 1e-12)
}
stopifnot(all(design[[2]] %*% c(1, -1, -1, -1, -1) == 0))
print(solve(design[[1]], mu))

# File size, wall time and the number of processors (5M1 and 5M2).
d <- expand.grid(n = c(6, 7, 9, 10), u = c(-1, 1), e = c(-1, 1))
d$size <- d$n + d$u
d$time <- 2 * d$n + d$e
check <- function(formula, expected) {
    b <- coef(lm(formula, d))
    print(round(b, 3))
    stopifnot(length(b) == length(expected), max(abs(b - expected)) < 1e-12)
}
check(time ~ size, c(32 / 7, 10 / 7))
check(time ~ size + n, c(0, 0, 2))

d$p <- d$n + d$u
d$time <- 10 + 1.2 * d$n - d$p + d$e
print(cor(d$n, d$p))
check(time ~ n, c(10, 0.2))
check(time ~ p, c(11.6 + 8 / 7, -1 / 7))
check(time ~ n + p, c(10, 1.2, -1))

# Covariance of the slopes given a unit residual variance (6M2).
set.seed(1995)
N <- 5000
X <- rnorm(N)
Z <- rnorm(N, mean = X, sd = 0.05)
Y <- rnorm(N, mean = Z)
round(cor(X, Z), 4)
M <- cbind(a = 1, X, Z)
V <- solve(crossprod(M) + diag(3))
b <- drop(V %*% crossprod(M, Y))
round(cbind(mean = b, sd = sqrt(diag(V))), 3)
round(cov2cor(V)["X", "Z"], 4)
round(sqrt(sum(V[2:3, 2:3])), 3)
stopifnot(cor(X, Z) > 0.99, cov2cor(V)[2, 3] < -0.99)
stopifnot(abs(sum(b[2:3]) - 1) < 0.1, abs(b[2]) < 3 * sqrt(V[2, 2]))

# Entropies in nats (7E2 to 7E4) and the sign of the WAIC penalty (7M4).
for (p in list(c(.7, .3), c(.2, .25, .25, .3), c(1, 1, 1, 0) / 3)) {
    p <- p[p > 0]
    print(-sum(p * log(p)))
}
waic <- c(16.4098404638955, 16.9915093637752)
lppd <- c(-7.31440324407321, -7.3011838990595)
penalty <- c(.890516987874561, 1.19457078282808)
print(waic / 2 + lppd)
stopifnot(max(abs(waic / 2 + lppd - penalty)) < 1e-10)
