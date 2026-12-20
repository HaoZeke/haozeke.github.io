program check_geometry
  use geometry
  implicit none
  type(circle) :: c

  c%radius = 5
  call compute_area(c%shape)
  print '(a,f10.6)', 'c%shape ', c%area
  if (c%area /= 0) error stop
  call compute_area(c)
  print '(a,f10.6)', 'c       ', c%area
  if (abs(c%area - 25 * acos(-1.0_c_double)) > 1.e-12_c_double) error stop
end program
